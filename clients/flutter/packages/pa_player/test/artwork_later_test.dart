// SPDX-License-Identifier: MPL-2.0
//
// UI-076: a cover that is still looked for when the music starts.
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';

void main() {
  test('the cover is asked for each time until it is known', () {
    String? cover;
    final r = PlayRequest(
      uri: '/a.flac',
      title: 'A',
      artworkLater: () => cover,
    );
    final moved = r.withUri('/b.flac', startPositionMs: 0);
    expect(r.artworkUri, isNull);
    cover = 'file:///cover.jpg';
    expect(r.artworkUri, cover);
    expect(moved.artworkUri, cover);
    // One that is known is not looked for.
    final known = PlayRequest(
      uri: '/a.flac',
      title: 'A',
      artworkUri: 'https://example.com/a.jpg',
      artworkLater: () => fail('asked'),
    );
    expect(known.artworkUri, 'https://example.com/a.jpg');
    expect(
      known.withUri('/b', startPositionMs: 0).artworkUri,
      'https://example.com/a.jpg',
    );
  });
}
