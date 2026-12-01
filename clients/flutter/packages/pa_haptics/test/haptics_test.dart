// SPDX-License-Identifier: MPL-2.0

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_haptics/pa_haptics.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeHapticsBackend fake;
  late DateTime now;
  var reduceMotion = false;

  Haptics make({bool supported = true}) =>
      Haptics(backend: fake, reduceMotion: () => reduceMotion, clock: () => now)
        ..supported = supported;

  setUp(() {
    fake = FakeHapticsBackend();
    now = DateTime(2026, 12, 1, 12);
    reduceMotion = false;
  });

  test('plays events on a phone with the chosen intensity', () {
    final h = make();
    h.fire(HapticEvent.tap);
    h.intensity.value = HapticIntensity.strong;
    h.fire(HapticEvent.success);
    expect(fake.played, [
      (HapticEvent.tap, HapticIntensity.medium),
      (HapticEvent.success, HapticIntensity.strong),
    ]);
  });

  test('desktop and TV (not supported) play nothing', () {
    final h = make(supported: false);
    for (final e in HapticEvent.values) {
      h.fire(e);
    }
    h.preview(HapticEvent.tap, HapticIntensity.strong);
    expect(fake.played, isEmpty);
  });

  test('the setting turns everything off', () {
    final h = make();
    h.enabled.value = false;
    h.fire(HapticEvent.toggleOn);
    h.fire(HapticEvent.error);
    expect(fake.played, isEmpty);
    expect(h.active, isFalse);
  });

  test('reduce motion keeps confirmations, drops decorative events', () {
    final h = make();
    reduceMotion = true;
    for (final e in HapticEvent.values) {
      h.fire(e);
    }
    expect(fake.events, [
      for (final e in HapticEvent.values)
        if (!e.decorative) e,
    ]);
    expect(fake.events, isNot(contains(HapticEvent.pageChange)));
    expect(fake.events, contains(HapticEvent.toggleOn));
  });

  test('a fast repeat of the same event is dropped', () {
    final h = make();
    h.fire(HapticEvent.scrubTick);
    now = now.add(const Duration(milliseconds: 10));
    h.fire(HapticEvent.scrubTick);
    h.fire(HapticEvent.scrubChapter); // another event is not throttled
    now = now.add(const Duration(milliseconds: 40));
    h.fire(HapticEvent.scrubTick);
    expect(fake.events, [
      HapticEvent.scrubTick,
      HapticEvent.scrubChapter,
      HapticEvent.scrubTick,
    ]);
  });

  test('preview plays even when the setting is off', () {
    final h = make();
    h.enabled.value = false;
    h.preview(HapticEvent.tap, HapticIntensity.light);
    expect(fake.played, [(HapticEvent.tap, HapticIntensity.light)]);
  });

  test('intensity names round-trip, unknown is medium', () {
    for (final i in HapticIntensity.values) {
      expect(HapticIntensity.fromName(i.name), i);
    }
    expect(HapticIntensity.fromName(null), HapticIntensity.medium);
    expect(HapticIntensity.fromName('max'), HapticIntensity.medium);
  });

  test('the method channel sends the event and intensity', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(MethodChannelHapticsBackend.channel, (
          c,
        ) async {
          calls.add(c);
          return true;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannelHapticsBackend.channel, null),
    );
    await const MethodChannelHapticsBackend().play(
      HapticEvent.longPress,
      HapticIntensity.light,
    );
    expect(calls.single.method, 'play');
    expect(calls.single.arguments, {
      'event': 'longPress',
      'intensity': 'light',
    });
  });

  test('a missing plugin is silent', () async {
    await const MethodChannelHapticsBackend().play(
      HapticEvent.tap,
      HapticIntensity.medium,
    );
  });

  testWidgets('HapticOnShow fires once, not on rebuilds', (tester) async {
    final previous = Haptics.debugReplace(make());
    addTearDown(() => Haptics.debugReplace(previous));
    Widget build(String text) => HapticOnShow(
      event: HapticEvent.error,
      child: Text(text, textDirection: TextDirection.ltr),
    );
    await tester.pumpWidget(build('a'));
    await tester.pumpWidget(build('b'));
    expect(fake.events, [HapticEvent.error]);
  });
}
