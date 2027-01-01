// SPDX-License-Identifier: MPL-2.0
//
// SRV-031: when the quality of a film away from home changes.

import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/src/engine/quality_governor.dart';

void main() {
  late QualityGovernor g;
  late Duration now;

  /// [seconds] looks, one a second; every move with the second it came at.
  List<(int, int?)> run(
    int seconds, {
    bool buffering = false,
    bool playing = true,
    bool away = true,
    bool known = true,
    int? kbps,
  }) {
    final moves = <(int, int?)>[];
    for (var i = 0; i < seconds; i++) {
      now += const Duration(seconds: 1);
      final m = g.sample(
        now,
        playing: playing,
        buffering: buffering,
        link: QualityLink(away: away, kbps: kbps, known: known),
      );
      if (m is QualityTo) moves.add((i + 1, m.kbps));
    }
    return moves;
  }

  setUp(() {
    now = Duration.zero;
    g = QualityGovernor(fileKbps: 50000)..opened(now);
  });

  test('at home the file is never touched', () {
    expect(run(300, away: false, buffering: true, kbps: 900), isEmpty);
    expect(g.kbps, isNull);
  });

  test('a stop away from home: the best quality the connection carries', () {
    expect(run(8, kbps: 6000), isEmpty);
    expect(run(5, buffering: true, kbps: 6000), [(5, 4000)]);
  });

  test('an unknown speed goes one step down, a tiny one to the last', () {
    run(10);
    expect(run(5, buffering: true), [(5, 8000)]);
    run(10);
    expect(run(5, buffering: true, kbps: 300), [(5, 700)]);
    run(10);
    expect(run(60, buffering: true, kbps: 300), isEmpty);
  });

  test('a hiccup changes nothing, three within a minute do', () {
    run(10, kbps: 9000);
    for (var i = 0; i < 2; i++) {
      expect(run(2, buffering: true, kbps: 9000), isEmpty);
      expect(run(10, kbps: 9000), isEmpty);
    }
    expect(run(2, buffering: true, kbps: 9000), [(1, 4000)]);
  });

  test('a pause and the first seconds do not count', () {
    expect(run(7, buffering: true, kbps: 900), isEmpty);
    expect(run(60, buffering: true, playing: false, kbps: 900), isEmpty);
  });

  test('back up after a quiet minute with room, straight to the file', () {
    run(10, kbps: 3000);
    expect(run(5, buffering: true, kbps: 3000).single.$2, 2000);
    expect(run(200, kbps: 3000), isEmpty, reason: '4000 needs 6400');
    expect(run(2, kbps: 7000), [(1, 4000)]);
    expect(run(70, kbps: 90000), [(59, null)]);
  });

  test('a way up that does not hold waits twice as long', () {
    run(10, kbps: 3000);
    run(5, buffering: true, kbps: 3000);
    expect(run(61, kbps: 7000).single.$2, 4000);
    run(8, kbps: 3000);
    expect(run(6, buffering: true, kbps: 3000).single.$2, 2000);
    expect(run(118, kbps: 7000), isEmpty);
    expect(run(2, kbps: 7000), [(1, 4000)]);
    // It holds: the wait is the first one again.
    run(95, kbps: 7000);
    expect(run(8, buffering: true, kbps: 3000).single.$2, 2000);
    expect(run(61, kbps: 7000).single.$2, 4000);
  });

  test('a weak server: the file as it is, and no more asking for a while', () {
    run(10, kbps: 3000);
    run(5, buffering: true, kbps: 3000);
    run(10, kbps: 9000);
    // The connection is fast, the film still stops.
    expect(run(5, buffering: true, kbps: 9000).single.$2, isNull);
    expect(run(200, buffering: true, kbps: 9000), isEmpty);
    expect(run(120, buffering: true, kbps: 3000).first.$2, 2000);
  });

  test('no free place at the server', () {
    run(10, kbps: 3000);
    expect(run(5, buffering: true, kbps: 3000), hasLength(1));
    g.refused(now, stays: null);
    expect(g.kbps, isNull);
    expect(run(290, buffering: true, kbps: 3000), isEmpty);
    expect(run(20, buffering: true, kbps: 3000), hasLength(1));
  });

  test('home again: the file at once', () {
    run(10, kbps: 3000);
    run(5, buffering: true, kbps: 3000);
    expect(run(1, away: false), [(1, null)]);
  });

  test('a lost connection is not home: the quality stays (BUG-791)', () {
    run(10, kbps: 3000);
    run(5, buffering: true, kbps: 3000);
    expect(g.kbps, 2000);
    expect(run(30, away: false, known: false), isEmpty);
    expect(run(30, away: false, known: false, buffering: true), isEmpty);
    expect(g.kbps, 2000);
    // It is back: the wait for data is new as well.
    expect(run(8, buffering: true, kbps: 3000), isEmpty);
    expect(run(20, kbps: 3000), isEmpty);
    expect(run(1, away: false), [(1, null)]);
  });

  test('a request the network lost is made again soon (BUG-791)', () {
    run(10, kbps: 3000);
    expect(run(5, buffering: true, kbps: 3000), hasLength(1));
    g.missed(now, stays: null);
    expect(g.kbps, isNull);
    expect(run(14, buffering: true, kbps: 3000), isEmpty);
    expect(run(2, buffering: true, kbps: 3000), [(1, 2000)]);

    // The third one in a row: the server is what cannot.
    g.missed(now, stays: null);
    expect(run(16, buffering: true, kbps: 3000), isNotEmpty);
    g.missed(now, stays: null);
    expect(run(290, buffering: true, kbps: 3000), isEmpty);
    expect(run(20, buffering: true, kbps: 3000), hasLength(1));
  });

  test('a lower quality that lost its server opens again (BUG-791)', () {
    const away = QualityLink(away: true);
    const cut = QualityLink(away: false, known: false);
    run(10, kbps: 3000);
    run(5, buffering: true, kbps: 3000);
    for (var i = 0; i < 10; i++) {
      expect(g.lost(now, link: cut), isTrue);
      now += const Duration(seconds: 1);
      expect(g.lost(now, link: cut), isFalse, reason: 'not at once');
      now += QualityGovernor.again;
    }
    expect(g.kbps, 2000, reason: 'without a way nothing is tried in vain');
    for (var i = 1; i <= QualityGovernor.misses; i++) {
      expect(g.kbps, 2000);
      expect(g.lost(now, link: away), isTrue);
      now += QualityGovernor.again;
    }
    expect(g.kbps, isNull);
  });

  test('a small file is not made bigger', () {
    g = QualityGovernor(fileKbps: 3000)..opened(now);
    run(10, kbps: 9000);
    expect(run(5, buffering: true), [(5, 2000)]);
  });
}
