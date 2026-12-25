// SPDX-License-Identifier: MPL-2.0
import 'package:pa_core/music_engine.dart';
import 'package:test/test.dart';

/// The C interface of the own music engine on the real library (MUS-011).
void main() {
  test('a broken track ends the queue and names itself', () async {
    final engine = NativeMusicEngine(sampleRate: 48000);
    addTearDown(engine.dispose);
    engine.command({
      'cmd': 'open',
      'uris': ['/kinolune-no-such-dir/я.flac', 'edl://nothing'],
      'index': 0,
      'position_ms': 0,
    });
    var status = engine.status();
    for (var i = 0; i < 400; i++) {
      if (status['ended'] == true && status['pending'] == false) break;
      await Future<void>.delayed(const Duration(milliseconds: 10));
      status = engine.status();
    }
    expect(status['ended'], isTrue);
    expect((status['failed']! as Map)['index'], 0);
    expect(status['index'], isNull);
  });

  test('the output has addresses to hand to native code', () {
    final engine = NativeMusicEngine(sampleRate: 44100);
    addTearDown(engine.dispose);
    final o = engine.retainOutput();
    expect([o.output, o.pull, o.release], everyElement(isNot(0)));
  });

  test('refused commands and a disposed engine throw', () {
    final engine = NativeMusicEngine(sampleRate: 48000);
    expect(() => engine.command({'cmd': 'dance'}), throwsStateError);
    engine
      ..dispose()
      ..dispose();
    expect(engine.status, throwsStateError);
    expect(() => NativeMusicEngine(sampleRate: 0), throwsStateError);
  });
}
