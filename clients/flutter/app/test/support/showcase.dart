// SPDX-License-Identifier: MPL-2.0
//
// SITE-008: the showcase library of the marketing screenshots — open movies
// of Blender Studio (CC BY) and public-domain classics with their real
// artwork. tool/showcase/fetch_showcase.py puts the images and a
// manifest.json into a folder outside git; KINOLUNE_SHOWCASE_DIR points
// here at that folder. Without it [showcaseLibrary] is null and the tests
// use the generated demo library. Music stays the demo's.

import 'dart:convert';
import 'dart:io';

import 'package:kinolune/fakes/demo_data.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';

import 'test_app.dart' show demoNow;

/// The library of `$KINOLUNE_SHOWCASE_DIR/manifest.json`, overviews in
/// `$KINOLUNE_SHOWCASE_LANG` (`en` by default, `ru`, `uk`); null without it.
FakeLibrary? showcaseLibrary() {
  final dir = Platform.environment['KINOLUNE_SHOWCASE_DIR'] ?? '';
  if (dir.isEmpty) return null;
  final lang = Platform.environment['KINOLUNE_SHOWCASE_LANG'] ?? 'en';
  final spec =
      jsonDecode(File('$dir/manifest.json').readAsStringSync())
          as Map<String, dynamic>;
  String? file(Object? name) => name == null ? null : '$dir/$name';
  String text(Object? o) {
    final m = o as Map<String, dynamic>? ?? const {};
    return (m[lang] ?? m['en'] ?? '') as String;
  }
  final t0 = demoNow.subtract(const Duration(days: 1));

  final items = <LibraryItem>[];
  final details = <String, ItemDetails>{};
  ItemDetails about(Map<String, dynamic> m, LibraryItem item, {bool tech = false}) =>
      ItemDetails(
        genres: [for (final g in m['genres'] as List) g as String],
        runtimeMs: item.durationMs,
        credits: [
          for (final name in (m['director'] as String).split(', '))
            CreditPerson(name: name, crew: true, job: 'Director'),
        ],
        tech: tech ? demoDetails(item).tech : null,
      );

  for (final (i, m) in (spec['movies'] as List).cast<Map<String, dynamic>>().indexed) {
    final title = m['title'] as String;
    final year = m['year'] as int;
    final poster = file(m['posterFile']);
    final item = LibraryItem(
      id: 'movie-${m['id']}',
      kind: ItemKind.movie,
      title: title,
      year: year,
      overview: text(m['overview']),
      filePath: '/media/Movies/$title ($year)/$title.$year.1080p.mkv',
      durationMs: (m['minutes'] as int) * 60000,
      posterUrl: poster,
      backdropUrl: file(m['backdropFile']) ?? poster,
      matchConfidence: 0.97,
      addedAt: t0.subtract(Duration(days: 2 + i * 3)),
    );
    items.add(item);
    details[item.id] = about(m, item, tech: true);
  }

  for (final (i, s) in (spec['shows'] as List).cast<Map<String, dynamic>>().indexed) {
    final title = s['title'] as String;
    final showId = 'show-${s['id']}';
    final poster = file(s['posterFile']);
    final backdrop = file(s['backdropFile']) ?? poster;
    final show = LibraryItem(
      id: showId,
      kind: ItemKind.show,
      title: title,
      year: s['year'] as int,
      overview: text(s['overview']),
      filePath: '/media/Shows/$title',
      posterUrl: poster,
      backdropUrl: backdrop,
      matchConfidence: 0.97,
      addedAt: t0.subtract(Duration(days: 1 + i * 4)),
    );
    items.add(show);
    details[showId] = about(s, show);
    for (final e in (s['episodes'] as List).cast<Map<String, dynamic>>()) {
      final se = e['season'] as int;
      final ep = e['episode'] as int;
      String two(int n) => n.toString().padLeft(2, '0');
      items.add(
        LibraryItem(
          id: '$showId-s${se}e$ep',
          kind: ItemKind.episode,
          title: e['title'] as String,
          showId: showId,
          season: se,
          episode: ep,
          year: s['year'] as int,
          overview: text(e['overview']),
          filePath:
              '/media/Shows/$title/Season ${two(se)}/'
              '$title - S${two(se)}E${two(ep)}.mkv',
          durationMs: (e['minutes'] as int) * 60000,
          backdropUrl: file(e['stillFile']) ?? backdrop,
          matchConfidence: 0.97,
        ),
      );
    }
  }

  items.addAll(buildDemoLibraryData(now: t0).tracks);

  // Something to continue on Home, if the titles are there.
  final ids = {for (final x in items) x.id: x};
  final progress = <Progress>[
    for (final (id, fraction, hoursAgo) in const [
      ('movie-tears-of-steel', .42, 1),
      ('show-caminandes-s1e2', .55, 3),
      ('movie-metropolis', .18, 26),
      ('movie-sintel', .66, 50),
    ])
      if (ids[id]?.durationMs case final ms?)
        Progress(
          itemId: id,
          positionMs: (ms * fraction).round(),
          durationMs: ms,
          updatedAt: t0.subtract(Duration(hours: hoursAgo)),
        ),
  ];
  return FakeLibrary.items(items, progress: progress, details: details);
}
