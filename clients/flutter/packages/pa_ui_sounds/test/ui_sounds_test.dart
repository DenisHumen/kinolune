// SPDX-License-Identifier: MPL-2.0
//
// UI-065: the interface sounds service — what plays, the throttle of a held
// arrow, one sound per key press, the setting and silence under a video.

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_ui_sounds/pa_ui_sounds.dart';

/// A service with a fake backend and a clock the test moves.
(UiSounds, FakeUiSoundsBackend, void Function(int ms)) _service({
  bool supported = true,
  bool enabled = true,
}) {
  final fake = FakeUiSoundsBackend();
  var now = DateTime(2026, 12, 4);
  final s = UiSounds(backend: fake, clock: () => now)
    ..supported = supported
    ..enabled.value = enabled;
  return (s, fake, (ms) => now = now.add(Duration(milliseconds: ms)));
}

/// The files of the package from the disk.
class _Files extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async {
    const start = 'packages/pa_ui_sounds/';
    expect(key, startsWith(start));
    return ByteData.sublistView(
      File(key.substring(start.length)).readAsBytesSync(),
    );
  }
}

/// Lets the microtask that plays the sounds of one key press run.
Future<void> _flush() => Future<void>.delayed(Duration.zero);

void main() {
  test('every sound plays and is preloaded once', () async {
    final (s, fake, tick) = _service();
    for (final sound in UiSound.values) {
      s.fire(sound);
      await _flush();
      tick(500);
    }
    expect(fake.sounds, UiSound.values);
    expect(fake.preloads, 1);
  });

  test('a mode begins: heard though the sounds are not on yet, but not with '
      'the setting off or over a film', () async {
    final (s, fake, _) = _service(supported: false);
    s.change(UiSound.lightsDown);
    expect(fake.sounds, [UiSound.lightsDown]);
    s
      ..enabled.value = false
      ..change(UiSound.lightsUp)
      ..enabled.value = true
      ..quiet = (() => true)
      ..change(UiSound.lightsUp)
      ..quiet = (() => false)
      ..music = (() => true)
      ..change(UiSound.lightsUp);
    expect(fake.sounds, [UiSound.lightsDown]);
  });

  test('nothing is heard over the music of a TV', () async {
    final (s, fake, tick) = _service();
    var music = true;
    s.music = () => music;
    s.fire(UiSound.select);
    await _flush();
    expect(fake.sounds, isEmpty);
    music = false;
    tick(500);
    s.fire(UiSound.select);
    await _flush();
    expect(fake.sounds, [UiSound.select]);
  });

  group('Windows is given the files', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannelUiSoundsBackend.channel;
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('once, all of them, before the first sound', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return true;
      });
      final backend = BytesUiSoundsBackend(bundle: _Files());
      await Future.wait([
        backend.preload(),
        backend.play(UiSound.focus, 2),
        backend.play(UiSound.back, 0),
      ]);
      expect([for (final c in calls) c.method], ['load', 'play', 'play']);
      final files = calls.first.arguments as Map<Object?, Object?>;
      expect(files.keys, [for (final s in UiSound.values) s.name]);
      expect((files['focus']! as List).length, 3);
      expect((files['focus']! as List).first, isA<Uint8List>());
      expect(calls[1].arguments, {'sound': 'focus', 'variant': 2});
    });

    test('no player there: silence, nothing thrown', () async {
      final backend = BytesUiSoundsBackend(bundle: _Files());
      await backend.preload();
      await backend.play(UiSound.select, 0);
    });
  });

  test('a held arrow ticks at most every 70 ms, in three pitches', () async {
    final (s, fake, tick) = _service();
    // 30 moves 25 ms apart (a held arrow repeats about this fast).
    for (var i = 0; i < 30; i++) {
      s.fire(UiSound.focus);
      await _flush();
      tick(25);
    }
    expect(fake.sounds.length, lessThanOrEqualTo(30 * 25 ~/ 70 + 1));
    expect(fake.sounds.length, greaterThanOrEqualTo(5));
    final variants = {for (final p in fake.played) p.$2};
    expect(variants, {0, 1, 2});
  });

  test('one key press plays one sound, the most telling', () async {
    final (s, fake, tick) = _service();
    s
      ..fire(UiSound.select)
      ..fire(UiSound.toggleOn);
    await _flush();
    tick(500);
    s
      ..fire(UiSound.select)
      ..fire(UiSound.back);
    await _flush();
    tick(500);
    s
      ..fire(UiSound.focus)
      ..fire(UiSound.page);
    await _flush();
    expect(fake.sounds, [UiSound.toggleOn, UiSound.select, UiSound.page]);
  });

  test('a focus tick right after another sound is dropped', () async {
    final (s, fake, tick) = _service();
    s.fire(UiSound.page);
    await _flush();
    tick(20);
    s.fire(UiSound.focus);
    await _flush();
    tick(200);
    s.fire(UiSound.focus);
    await _flush();
    expect(fake.sounds, [UiSound.page, UiSound.focus]);
  });

  test('off, unsupported or under a video: silence', () async {
    final (off, offFake, _) = _service(enabled: false);
    off.fire(UiSound.select);
    await _flush();
    expect(offFake.played, isEmpty);
    expect(offFake.preloads, 0, reason: 'nothing is loaded while off');

    final (no, noFake, _) = _service(supported: false);
    no.fire(UiSound.select);
    await _flush();
    expect(noFake.played, isEmpty);
    // The switch itself is heard: a computer outside of its TV mode.
    no.preview(UiSound.toggleOn);
    expect(noFake.sounds, [UiSound.toggleOn]);

    final (s, fake, tick) = _service();
    var video = true;
    s.quiet = () => video;
    s.fire(UiSound.select);
    await _flush();
    expect(fake.played, isEmpty);
    video = false;
    final release = s.holdQuiet();
    s.fire(UiSound.select);
    await _flush();
    expect(fake.played, isEmpty);
    release();
    release(); // twice is harmless
    tick(500);
    s.fire(UiSound.select);
    await _flush();
    expect(fake.sounds, [UiSound.select]);
  });

  test('a backend that plays nothing is not supported', () {
    final s = UiSounds(backend: const NoopUiSoundsBackend())..supported = true;
    expect(s.supported, isFalse);
  });

  test('preview plays at once, even when the setting is off', () async {
    final (s, fake, _) = _service(enabled: false);
    s.preview(UiSound.toggleOn);
    await _flush();
    expect(fake.sounds, [UiSound.toggleOn]);
  });

  testWidgets('UiSoundOnShow plays once, not on a rebuild', (t) async {
    final (s, fake, tick) = _service();
    final previous = UiSounds.debugReplace(s);
    addTearDown(() => UiSounds.debugReplace(previous));
    Widget app(String text) => Directionality(
      textDirection: TextDirection.ltr,
      child: UiSoundOnShow(sound: UiSound.error, child: Text(text)),
    );
    await t.pumpWidget(app('a'));
    await t.pump();
    tick(500);
    await t.pumpWidget(app('b'));
    await t.pump();
    expect(fake.sounds, [UiSound.error]);
  });

  test('every file of every sound is in the package', () {
    for (final sound in UiSound.values) {
      for (final f in sound.files) {
        expect(File(UiSound.asset(f)).existsSync(), isTrue, reason: f);
      }
    }
  });

  test('the files are short and quiet WAVs', () {
    for (final sound in UiSound.values) {
      for (final f in sound.files) {
        final bytes = File(UiSound.asset(f)).readAsBytesSync();
        expect(String.fromCharCodes(bytes.sublist(0, 4)), 'RIFF', reason: f);
        expect(String.fromCharCodes(bytes.sublist(8, 12)), 'WAVE', reason: f);
        final data = ByteData.sublistView(bytes);
        final rate = data.getUint32(24, Endian.little);
        final pcm = bytes.length - 44;
        final ms = pcm / 2 / rate * 1000;
        // The bell of an achievement rings on, and so do the lights: not an
        // answer to a key.
        final longest = switch (sound) {
          UiSound.unlock || UiSound.lightsDown => 700,
          UiSound.lightsUp => 350,
          _ => 250,
        };
        expect(ms, inInclusiveRange(30, longest), reason: f);
        var peak = 0;
        for (var i = 44; i + 1 < bytes.length; i += 2) {
          peak = math.max(peak, data.getInt16(i, Endian.little).abs());
        }
        // About -18 dBFS or quieter (0.126 of full scale), never silent.
        expect(peak / 32768, inInclusiveRange(0.03, 0.13), reason: f);
      }
    }
  });
}
