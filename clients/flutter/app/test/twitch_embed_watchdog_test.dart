// SPDX-License-Identifier: MPL-2.0
//
// BUG-029: the stall watchdog of a live Twitch embed — a position that
// stops moving while the player plays is "stuck" only after longer than an
// ad break, never before the position has moved once, never while paused;
// automatic reloads are limited per half hour and survive a new page.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/twitch/twitch_embed_watchdog.dart';

void main() {
  late DateTime now;
  TwitchEmbedWatchdog make() => TwitchEmbedWatchdog(clock: () => now);
  Duration s(int seconds) => Duration(seconds: seconds);

  /// Reports [position] every 5 s for [seconds] seconds; the last result.
  TwitchEmbedStall standFor(
    TwitchEmbedWatchdog w,
    int seconds, {
    int position = 100,
    bool paused = false,
  }) {
    var stall = TwitchEmbedStall.none;
    for (var t = 0; t < seconds; t += 5) {
      now = now.add(s(5));
      stall = w.tick(s(position), paused: paused);
    }
    return stall;
  }

  setUp(() => now = DateTime(2026, 12, 4, 10, 27));

  test('a moving stream is never stuck', () {
    final w = make();
    for (var at = 0; at < 600; at += 5) {
      now = now.add(s(5));
      expect(w.tick(s(at), paused: false), TwitchEmbedStall.none);
    }
  });

  test('stuck once the position stood longer than an ad break', () {
    final w = make();
    expect(w.tick(s(95), paused: false), TwitchEmbedStall.none);
    now = now.add(s(5));
    expect(w.tick(s(100), paused: false), TwitchEmbedStall.none);
    // A whole ad break (3 min) with the clock held: still none.
    expect(standFor(w, 180), TwitchEmbedStall.none);
    expect(standFor(w, 20), TwitchEmbedStall.stuck);
    // It moves again: none.
    now = now.add(s(5));
    expect(w.tick(s(110), paused: false), TwitchEmbedStall.none);
  });

  test('a position that never moved is not judged', () {
    final w = make();
    expect(standFor(w, 900, position: 0), TwitchEmbedStall.none);
  });

  test('paused time does not count', () {
    final w = make();
    w.tick(s(95), paused: false);
    now = now.add(s(5));
    w.tick(s(100), paused: false);
    expect(standFor(w, 900, paused: true), TwitchEmbedStall.none);
    // Playing again from the same position: counted from now.
    expect(standFor(w, 150), TwitchEmbedStall.none);
    expect(standFor(w, 60), TwitchEmbedStall.stuck);
  });

  test('a jump back (a new stream session) counts as moving', () {
    final w = make();
    w.tick(s(95), paused: false);
    now = now.add(s(5));
    w.tick(s(100), paused: false);
    standFor(w, 150);
    now = now.add(s(5));
    expect(w.tick(s(3), paused: false), TwitchEmbedStall.none);
    expect(standFor(w, 150, position: 3), TwitchEmbedStall.none);
  });

  test('reloads: three per half hour, the history survives a new page', () {
    final w = make();
    expect(w.takeReload(), isTrue);
    w.restart();
    now = now.add(const Duration(minutes: 5));
    expect(w.takeReload(), isTrue);
    w.restart();
    now = now.add(const Duration(minutes: 5));
    expect(w.takeReload(), isTrue);
    w.restart();
    now = now.add(const Duration(minutes: 5));
    expect(w.takeReload(), isFalse);
    expect(w.reloadsInWindow, 3);
    // The first one leaves the window 30 min after it.
    now = now.add(const Duration(minutes: 15));
    expect(w.takeReload(), isTrue);
  });

  test('a new page must move again before it is judged', () {
    final w = make();
    w.tick(s(95), paused: false);
    now = now.add(s(5));
    w.tick(s(100), paused: false);
    w.restart();
    expect(standFor(w, 900), TwitchEmbedStall.none);
  });
}
