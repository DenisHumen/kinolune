// SPDX-License-Identifier: MPL-2.0
//
// PLAY-023: when the phone does not vibrate with the film.

import 'package:flutter_test/flutter_test.dart';
import 'package:pa_haptics/pa_haptics.dart';

void main() {
  FilmHapticsBlock? check({
    bool enabled = true,
    bool supported = true,
    bool foreground = true,
    bool pictureInPicture = false,
    bool inHand = true,
    FilmHapticsSurroundings around = const FilmHapticsSurroundings(),
  }) => FilmHapticsGate.check(
    enabled: enabled,
    supported: supported,
    foreground: foreground,
    pictureInPicture: pictureInPicture,
    inHand: inHand,
    around: around,
  );

  FilmHapticsBlock? route(Set<SoundRoute> routes) =>
      check(around: FilmHapticsSurroundings(routes: routes));

  test('in the hand with the own speaker it plays', () {
    expect(check(), isNull);
    expect(route({}), isNull);
  });

  test('every rule switches it off', () {
    expect(check(supported: false), FilmHapticsBlock.unsupported);
    expect(check(enabled: false), FilmHapticsBlock.off);
    expect(check(foreground: false), FilmHapticsBlock.background);
    expect(check(pictureInPicture: true), FilmHapticsBlock.pictureInPicture);
    expect(check(inHand: false), FilmHapticsBlock.notInHand);
    expect(route({SoundRoute.headphones}), FilmHapticsBlock.headphones);
    expect(route({SoundRoute.airplay}), FilmHapticsBlock.airplay);
    expect(route({SoundRoute.cast}), FilmHapticsBlock.cast);
    expect(route({SoundRoute.display}), FilmHapticsBlock.externalDisplay);
    expect(
      route({SoundRoute.speaker, SoundRoute.other}),
      FilmHapticsBlock.otherOutput,
    );
    expect(
      check(around: const FilmHapticsSurroundings(externalDisplay: true)),
      FilmHapticsBlock.externalDisplay,
    );
    expect(
      check(around: const FilmHapticsSurroundings(lowPowerMode: true)),
      FilmHapticsBlock.lowPowerMode,
    );
  });

  test('the battery: below 20 % only, unknown does not count', () {
    FilmHapticsBlock? at(double? level) =>
        check(around: FilmHapticsSurroundings(battery: level));
    expect(at(0.19), FilmHapticsBlock.lowBattery);
    expect(at(0.20), isNull);
    expect(at(null), isNull);
  });

  test('what the platform sends', () {
    final s = FilmHapticsSurroundings.fromMap({
      'routes': ['speaker', 'airplay', 'somethingNew'],
      'externalDisplay': true,
      'lowPowerMode': true,
      'battery': 0.5,
    });
    expect(s.routes, {
      SoundRoute.speaker,
      SoundRoute.airplay,
      SoundRoute.other,
    });
    expect((s.externalDisplay, s.lowPowerMode, s.battery), (true, true, 0.5));
    expect(FilmHapticsSurroundings.fromMap({'battery': -1.0}).battery, isNull);
  });

  group('HoldDetector', () {
    HoldSample second(double tilt, {bool faceDown = false}) =>
        HoldSample(seconds: 1, tilt: tilt, faceDown: faceDown);

    test('a table is noticed after 8 s, a hand at once', () {
      final d = HoldDetector();
      for (var i = 0; i < 7; i++) {
        expect(d.add(second(0.02)), isFalse);
      }
      expect(d.add(second(0.02)), isTrue);
      expect(d.inHand, isFalse);
      expect(d.add(second(0.2)), isFalse, reason: 'a knock on the table');
      expect(d.inHand, isFalse);
      expect(d.add(second(2)), isTrue);
      expect(d.inHand, isTrue);
    });

    test('a hand is never still', () {
      final d = HoldDetector();
      for (var i = 0; i < 120; i++) {
        d.add(second(i % 5 == 0 ? 0.3 : 0.1));
      }
      expect(d.inHand, isTrue);
    });

    test('face down is noticed sooner', () {
      final d = HoldDetector();
      d.add(second(1, faceDown: true));
      expect(d.inHand, isTrue);
      d.add(second(1, faceDown: true));
      expect(d.inHand, isFalse);
      d.add(second(1));
      expect(d.inHand, isTrue);
    });
  });
}
