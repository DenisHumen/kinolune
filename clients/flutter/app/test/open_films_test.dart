// SPDX-License-Identifier: MPL-2.0
//
// DOC-015: the demo library's open films use bundled posters and stills.

import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/demo_data.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/open_films.dart';
import 'package:kinolune/widgets/artwork_image.dart';

void main() {
  test('open films come first, with assets on disk', () {
    final d = buildDemoLibraryData(openFilms: true);
    expect(d.movies.first.title, 'Sintel');
    expect(d.shows.first.id, openShowId);
    final urls = [
      for (final x in [...d.movies, ...d.shows, ...d.episodes])
        for (final u in [x.posterUrl, x.backdropUrl])
          if (u != null && u.startsWith(kAssetArtScheme)) u,
    ];
    expect(urls, hasLength(openFilms.length * 2 + 2 + 3));
    for (final u in urls) {
      expect(
        File(u.substring(kAssetArtScheme.length)).existsSync(),
        isTrue,
        reason: u,
      );
    }
    expect(d.progress.first.itemId, 'movie-sintel');
  });

  test('without the flag the demo library is unchanged', () {
    final d = buildDemoLibraryData();
    expect(d.movies.first.title, 'The Quiet Orbit');
    expect(d.movies.any((m) => m.title == 'Sintel'), isFalse);
  });

  test('asset: art loads from the bundle', () {
    expect(
      artworkSource('${kAssetArtScheme}assets/demo-films/sintel-poster.jpg'),
      isA<AssetImage>(),
    );
  });

  test('open films have real credits and no made-up rating', () async {
    final lib = FakeLibrary.demo(openFilms: true);
    final d = await lib.details('movie-sintel');
    expect(d.ratings, isEmpty);
    expect(d.credits.where((c) => c.job == 'Director').map((c) => c.name), [
      'Colin Levy',
    ]);
    final ep = await lib.details('$openShowId-s1e1');
    expect(ep.tech, isNotNull);
    expect(
      (await lib.details(openShowId)).credits.single.name,
      openShowDirector,
    );
  });
}
