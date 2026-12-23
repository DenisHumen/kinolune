// SPDX-License-Identifier: MPL-2.0
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/src/engine/passthrough_guard.dart';

void main() {
  // What libmpv 0.42 writes when headphones get a Dolby bitstream.
  const first = (
    prefix: 'ao/wasapi',
    text: 'Received failure from audio thread',
  );
  const last = (
    prefix: 'ao',
    text: "Failed to initialize audio driver 'wasapi'",
  );

  test('a refused format: decode, once, and it is not the file', () {
    final g = PassthroughGuard()..codecs = 'ac3,dts';
    expect(g.onLog(prefix: first.prefix, text: first.text), (
      about: true,
      decode: false,
    ));
    expect(g.onLog(prefix: last.prefix, text: last.text), (
      about: true,
      decode: true,
    ));
    expect(g.codecs, isEmpty);
    // The device refuses PCM as well: an ordinary failure.
    expect(g.onLog(prefix: last.prefix, text: last.text), (
      about: false,
      decode: false,
    ));
  });

  test('other messages, and a player that decodes, are left alone', () {
    final g = PassthroughGuard()..codecs = 'ac3';
    expect(g.onLog(prefix: 'file', text: 'Cannot open file').about, isFalse);
    expect(g.codecs, 'ac3');
    expect(
      PassthroughGuard().onLog(prefix: last.prefix, text: last.text).about,
      isFalse,
    );
  });
}
