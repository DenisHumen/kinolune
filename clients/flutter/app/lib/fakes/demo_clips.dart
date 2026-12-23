// SPDX-License-Identifier: MPL-2.0
//
// PKG-013: the demo library of a store build plays real video. The clips are
// listed in assets/demo-clips/clips.json (freely licensed, with their
// authors); the video files are made by tools/demo/clips.py before a store
// build and are not in the repository. A build without them keeps the demo
// of pictures (`FakeLibrary.demo`).

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../integration/library.dart';
import '../widgets/artwork_image.dart' show kAssetArtScheme;
import 'fake_library.dart';

/// A clip of clips.json.
class DemoClip {
  const DemoClip({
    required this.id,
    required this.file,
    required this.title,
    required this.year,
    required this.seconds,
    required this.overview,
    required this.director,
    required this.genres,
    required this.poster,
    required this.backdrop,
    required this.attribution,
  });

  factory DemoClip.fromJson(Map<String, dynamic> json) => DemoClip(
    id: json['id'] as String,
    file: json['file'] as String,
    title: json['title'] as String,
    year: json['year'] as int,
    seconds: json['seconds'] as int,
    overview: json['overview'] as String,
    director: json['director'] as String,
    genres: (json['genres'] as List).cast<String>(),
    poster: json['poster'] as String,
    backdrop: json['backdrop'] as String,
    attribution: json['attribution'] as String,
  );

  final String id;
  final String file;
  final String title;
  final int year;
  final int seconds;
  final String overview;
  final String director;
  final List<String> genres;
  final String poster;
  final String backdrop;

  /// Author, licence and what was changed: shown with the description.
  final String attribution;

  /// The library item that plays [path].
  LibraryItem item(String path) => LibraryItem(
    id: id,
    kind: ItemKind.movie,
    title: title,
    year: year,
    overview: '$overview\n\n$attribution',
    filePath: path,
    posterUrl: '${kAssetArtScheme}assets/demo-films/$poster',
    backdropUrl: '${kAssetArtScheme}assets/demo-films/$backdrop',
    durationMs: seconds * 1000,
    addedAt: DateTime.now(),
  );

  ItemDetails get details => ItemDetails(
    genres: genres,
    runtimeMs: seconds * 1000,
    credits: [CreditPerson(name: director, crew: true, job: 'Director')],
  );
}

/// Finds the bundled clips and makes the demo library of them.
class DemoClips {
  const DemoClips({this.bundle, this.directory});

  static const _assets = 'assets/demo-clips';

  /// Null: the app's own assets.
  final AssetBundle? bundle;

  /// Where the clips are unpacked; null: the cache of the app.
  final Future<Directory> Function()? directory;

  /// The clips whose video is in this build.
  Future<List<DemoClip>> bundled() async {
    final from = bundle ?? rootBundle;
    final assets = (await AssetManifest.loadFromAssetBundle(from))
        .listAssets()
        .toSet();
    if (!assets.contains('$_assets/clips.json')) return const [];
    final json = jsonDecode(
      await from.loadString('$_assets/clips.json'),
    ) as Map<String, dynamic>;
    return [
      for (final c in (json['clips'] as List).cast<Map<String, dynamic>>())
        if (assets.contains('$_assets/${c['file']}')) DemoClip.fromJson(c),
    ];
  }

  /// A library of the clips, each of which plays; null when this build has
  /// none or they cannot be unpacked.
  Future<FakeLibrary?> library() async {
    try {
      final clips = await bundled();
      if (clips.isEmpty) return null;
      final cache = await (directory ?? getApplicationCacheDirectory)();
      final folder = Directory(p.join(cache.path, 'demo-clips'));
      await folder.create(recursive: true);
      return FakeLibrary.items(
        [for (final c in clips) c.item(await _unpack(c, folder))],
        details: {for (final c in clips) c.id: c.details},
      );
    } catch (e) {
      debugPrint('Demo clips not opened: $e');
      return null;
    }
  }

  /// The clip as a file: every player opens files, not every one assets.
  Future<String> _unpack(DemoClip clip, Directory folder) async {
    final data = await (bundle ?? rootBundle).load('$_assets/${clip.file}');
    final file = File(p.join(folder.path, clip.file));
    if (!await file.exists() || await file.length() != data.lengthInBytes) {
      // Whole or not at all: a cut file would have another length.
      final part = File('${file.path}.part');
      await part.writeAsBytes(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        flush: true,
      );
      await part.rename(file.path);
    }
    return file.path;
  }
}
