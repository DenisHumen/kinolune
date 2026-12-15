// SPDX-License-Identifier: MPL-2.0
// BUG-114: the «new in the library» banner waits for its first title's
// artwork before it shows, at most a few seconds.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/notices/notice_feeds.dart';

LibraryItem _film({String? poster}) => LibraryItem(
  id: 'm1',
  kind: ItemKind.movie,
  title: 'Goblin Slayer',
  filePath: '/m/goblin.mkv',
  posterUrl: poster,
);

void main() {
  test('waits until the metadata brings the poster', () async {
    var reads = 0;
    final got = await waitForArt(
      _film(),
      (_) async => ++reads < 3 ? _film() : _film(poster: 'core://art/1'),
      wait: const Duration(seconds: 5),
      step: const Duration(milliseconds: 10),
    );
    expect(got.posterUrl, 'core://art/1');
    expect(reads, 3);
  });

  test('gives up after the wait and shows what it has', () async {
    final started = DateTime.now();
    final got = await waitForArt(
      _film(),
      (_) async => _film(),
      wait: const Duration(milliseconds: 120),
      step: const Duration(milliseconds: 10),
    );
    expect(got.posterUrl, isNull);
    expect(DateTime.now().difference(started).inMilliseconds, lessThan(1000));
  });

  test('a title that has art is not read again', () async {
    var reads = 0;
    final got = await waitForArt(
      _film(poster: 'core://art/2'),
      (_) async {
        reads++;
        return null;
      },
      wait: const Duration(seconds: 5),
    );
    expect(got.posterUrl, 'core://art/2');
    expect(reads, 0);
  });
}
