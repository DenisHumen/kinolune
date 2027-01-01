// SPDX-License-Identifier: MPL-2.0
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

void main() {
  test('silence and back', () {
    final loud = PlayerLoudness(40);
    loud.toggle();
    expect(loud.value, 0);
    loud.toggle();
    expect(loud.value, 40);
    loud
      ..step(-30)
      ..step(-30);
    expect(loud.value, 0);
    loud.toggle();
    expect(loud.value, 10);
    loud.value = 900;
    expect(loud.value, 100);
  });

  test('the music follows it; at 100 nobody touches the output', () async {
    final engine = FakePlayerEngine();
    final loud = PlayerLoudness();
    final music = MusicPlayerController(
      engineFactory: ({bool video = true}) => engine,
      loudness: loud,
    );
    await music.play([const PlayRequest(uri: '/a.flac', title: 'a')]);
    expect(engine.calls.where((c) => c.startsWith('volume')), isEmpty);
    loud.value = 50;
    expect(engine.state.value.volume, 50);
    // A short sound of another app is quieter than that, then back to it.
    await music.setDucked(true);
    expect(engine.state.value.volume, 10);
    await music.setDucked(false);
    expect(engine.state.value.volume, 50);
    music.dispose();
    loud.value = 70;
    expect(engine.state.value.volume, 50);
  });

  testWidgets('a film starts as loud as the one before, never muted', (
    t,
  ) async {
    final loud = PlayerLoudness(60);
    late FakePlayerEngine engine;
    Future<PlayerScreenState> film(String uri) async {
      engine = FakePlayerEngine();
      await t.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            key: ValueKey(uri),
            request: PlayRequest(uri: uri, title: uri),
            engineFactory: ({bool video = true}) => engine,
            loudness: loud,
            onProgress: (_, _) {},
          ),
        ),
      );
      await t.pump(const Duration(milliseconds: 300));
      return t.state(find.byType(PlayerScreen));
    }

    final first = await film('/1.mkv');
    expect(engine.state.value.volume, 60);
    first.setVolume(45);
    expect(loud.value, 45);
    // From the quick menu.
    loud.step(-5);
    expect(engine.state.value.volume, 40);
    first.toggleMute();
    expect(loud.value, 0);
    await film('/2.mkv');
    expect(engine.state.value.volume, 40);
    expect(loud.value, 40);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 2));
  });
}
