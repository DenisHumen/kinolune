// SPDX-License-Identifier: MPL-2.0
// RustLibrary (UI-024): the Library interface on the Rust core. These tests
// call the real native core built by pa_core's Native Assets hook.

import 'dart:io';

import 'package:pa_core/pa_core.dart' show CoreWatchEvent;
import 'package:pa_library/pa_library.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' show sqlite3;
import 'package:test/test.dart';

import 'native_library.dart';

/// A fake media file with content unique to [seed] (fingerprints differ).
void media(String root, String rel, int seed) {
  final f = File(p.join(root, rel));
  f.parent.createSync(recursive: true);
  f.writeAsBytesSync(List.generate(150000, (i) => (i * 31 + seed) & 0xff));
}

void main() {
  late Directory tmp;
  late String root;

  setUpAll(() async {
    await RustLibrary.ensureInitialized(
      externalLibrary: openBuiltCoreLibrary(),
    );
  });

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('pa_rust_lib_');
    root = p.join(tmp.path, 'media');
    media(root, 'Movies/The.Matrix.1999.1080p.BluRay.x264-GRP.mkv', 1);
    media(root, 'Movies/Inception (2010)/inception.mkv', 2);
    File(
      p.join(root, 'Movies/Inception (2010)/poster.jpg'),
    ).writeAsBytesSync([1]);
    media(root, 'TV/Breaking Bad/Season 1/Breaking.Bad.S01E01.720p.mkv', 3);
    media(root, 'TV/Breaking Bad/Season 1/Breaking.Bad.S01E02.720p.mkv', 4);
    media(
      root,
      'Music/Queen/A Night at the Opera/11 - Bohemian Rhapsody.mp3',
      5,
    );
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  Future<MediaSource> addMedia(Library lib) => lib.addSource(
    MediaSource(
      id: '',
      kind: SourceKind.localFolder,
      name: 'Media',
      path: root,
    ),
  );

  test('a list of films looks for no pictures until one is asked for '
      '(UI-076)', () async {
    final lib = await RustLibrary.open(p.join(tmp.path, 'db', 'core.db'));
    addTearDown(lib.close);
    await addMedia(lib);
    await lib.scan().drain<void>();
    File(p.join(root, 'Movies/Inception (2010)/poster.jpg')).deleteSync();

    // The folders are not read for the list: a picture put there after it
    // is still found.
    final movies = await lib.movies().first;
    final late = File(
      p.join(root, 'Movies/The.Matrix.1999.1080p.BluRay.x264-GRP-poster.jpg'),
    )..writeAsBytesSync([1]);
    final matrix = movies.last;
    // Comparing asks for nothing either.
    expect(matrix, (await lib.movies().first).last);
    expect(matrix.hashCode, (await lib.movies().first).last.hashCode);
    final told = lib.picturesFound.first;
    expect(matrix.posterUrl, isNull, reason: 'nobody waits for the drive');
    expect(await told, matrix.posterFolder);
    expect(matrix.posterUrl, endsWith('-poster.jpg'));
    expect(await movies.first.findPoster(), isNull);

    // Read once: the picture stays though the file is gone.
    late.deleteSync();
    expect(await matrix.findPoster(), endsWith('-poster.jpg'));
    final version = matrix.withFile(matrix.filePath);
    expect(version.posterUrl, matrix.posterUrl);
    expect(version, matrix);
    expect(matrix.renumbered(1, 2).posterUrl, matrix.posterUrl);
  });

  test(
    'scan, views, progress and search through the Library interface',
    () async {
      final lib = await RustLibrary.open(p.join(tmp.path, 'db', 'core.db'));
      addTearDown(lib.close);
      final src = await addMedia(lib);
      expect(int.tryParse(src.id), isNotNull);
      expect((await lib.sources()).single.path, root);

      final events = await lib.scan().toList();
      expect(events.last.isDone, isTrue);
      expect(events.last.filesFound, 5);
      expect(events.expand((e) => e.errors), isEmpty);

      final movies = await lib.movies().first;
      expect(movies.map((m) => (m.title, m.year)), [
        ('Inception', 2010),
        ('The Matrix', 1999),
      ]);
      expect(await movies.first.findPoster(), endsWith('poster.jpg'));
      expect(
        movies.last.filePath,
        p.join(root, 'Movies/The.Matrix.1999.1080p.BluRay.x264-GRP.mkv'),
      );

      final shows = await lib.shows().first;
      expect(shows.single.title, 'Breaking Bad');
      expect(shows.single.kind, ItemKind.show);
      final eps = await lib.episodes(shows.single.id).first;
      expect(eps.map((e) => (e.season, e.episode)), [(1, 1), (1, 2)]);
      expect(eps.first.showId, shows.single.id);
      // BUG-014: no title in the name and no provider: the app's words.
      expect(eps.first.title, 'Episode 1');
      UntitledEpisode.title = (n) => 'Серия $n';
      addTearDown(() => UntitledEpisode.title = UntitledEpisode.english);
      final named = await lib.episodes(shows.single.id).first;
      expect(named.map((e) => e.title), ['Серия 1', 'Серия 2']);

      final tracks = await lib.tracks().first;
      expect(tracks.single.kind, ItemKind.track);
      expect(await lib.recentlyAdded(kind: ItemKind.show).first, hasLength(1));

      // Progress and "Continue watching" update the stream.
      final cw = lib.continueWatching();
      final updates = cw.take(2).toList();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await lib.saveProgress(
        Progress(
          itemId: movies.last.id,
          positionMs: 600000,
          durationMs: 8000000,
          updatedAt: DateTime.fromMillisecondsSinceEpoch(1000),
        ),
      );
      final rows = (await updates).last;
      expect(rows.single.$1.id, movies.last.id);
      expect(rows.single.$2.positionMs, 600000);
      expect((await lib.progress(movies.last.id))!.durationMs, 8000000);

      // Up Next after a finished episode.
      await lib.saveProgress(
        Progress(
          itemId: eps.first.id,
          positionMs: 2990000,
          durationMs: 3000000,
          updatedAt: DateTime.fromMillisecondsSinceEpoch(2000),
        ),
      );
      final row = await lib.continueWatching().first;
      expect(row.first.$1.id, eps.last.id);

      expect((await lib.search('matrix')).first.title, 'The Matrix');
      expect(await lib.search('  '), isEmpty);
      expect(await lib.item('nope'), isNull);

      await lib.fixMatch(eps.first.id, title: 'Во все тяжкие', year: 2008);
      final fixed = await lib.item(shows.single.id);
      expect((fixed!.title, fixed.year), ('Во все тяжкие', 2008));
      expect(
        () => lib.fixMatch('m999999', title: 'x'),
        throwsA(isA<ArgumentError>()),
      );

      await lib.removeSource(src.id);
      expect(await lib.movies().first, isEmpty);
    },
  );

  test('BUG-459: a show marked by hand is shown watched at once', () async {
    final root = p.join(tmp.path, 'marks');
    for (var i = 1; i <= 3; i++) {
      File(p.join(root, 'Old Show (1949)', 'Old.Show.S01E0$i.mkv'))
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(List.generate(150000, (b) => (b * 31 + i) & 0xff));
    }
    final lib = await RustLibrary.open(':memory:');
    await lib.addSource(
      MediaSource(
        id: '',
        kind: SourceKind.localFolder,
        name: 'Marks',
        path: root,
      ),
    );
    await lib.scan().drain<void>();
    final show = (await lib.shows().first).single;
    final episodes = await lib.episodes(show.id).first;
    expect(episodes, hasLength(3));
    final watched = lib
        .watchQuery(
          const LibraryQuery(
            ItemKind.show,
            filter: LibraryFilter(watched: {WatchState.watched}),
          ),
        )
        .firstWhere((page) => page.items.isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final since = Stopwatch()..start();
    for (final e in episodes) {
      await lib.saveProgress(
        Progress(
          itemId: e.id,
          positionMs: 1000,
          durationMs: 1000,
          updatedAt: DateTime.now(),
          watched: true,
        ),
      );
    }
    await watched;
    expect(since.elapsed, lessThan(RustLibrary.progressNotifyGap ~/ 2));
    await lib.close();
  });

  test('imports the v0 database of the Dart library once', () async {
    final v0Path = p.join(tmp.path, 'kinolune.db');
    final v0 = await Library.open(v0Path);
    await addMedia(v0);
    await v0.scan().drain<void>();
    final v0Movies = await v0.movies().first;
    final matrix = v0Movies.firstWhere((m) => m.title == 'The Matrix');
    await v0.saveProgress(
      Progress(
        itemId: matrix.id,
        positionMs: 1000000,
        durationMs: 8000000,
        updatedAt: DateTime.fromMillisecondsSinceEpoch(5000),
      ),
    );
    await v0.close();

    final corePath = p.join(tmp.path, 'kinolune-core.db');
    final lib = await RustLibrary.open(
      corePath,
      legacyV0Path: v0Path,
      renameLegacyV0: false,
    );
    expect(File(v0Path).existsSync(), isTrue);
    final movies = await lib.movies().first;
    expect(movies.map((m) => m.title), ['Inception', 'The Matrix']);
    final cw = await lib.continueWatching().first;
    expect(cw.single.$1.title, 'The Matrix');
    expect(cw.single.$2.positionMs, 1000000);
    expect(await lib.shows().first, hasLength(1));

    // A second import (next start) adds nothing; then the file is renamed.
    final again = await lib.importLegacyV0(v0Path);
    expect(again!.matched, 0);
    expect(again.progress, 0);
    expect(File(v0Path).existsSync(), isFalse);
    expect(File('$v0Path.v0.bak').existsSync(), isTrue);
    expect(await lib.importLegacyV0(v0Path), isNull);
    expect(await lib.movies().first, hasLength(2));
    await lib.close();
  });

  test(':memory: opens a temporary database', () async {
    final lib = await RustLibrary.open(':memory:');
    expect(await lib.sources(), isEmpty);
    await lib.setTmdbApiKey(' k ');
    expect(await lib.tmdbApiKey(), 'k');
    await lib.close();
  });

  test('a Twitch VOD without a file plays online from its position '
      '(TWI-015)', () async {
    final lib = await RustLibrary.open(':memory:');
    const key = 'twitch:vod:9101';
    expect(await lib.twitchResume(key), isNull);
    await lib.saveProgress(
      Progress(
        itemId: key,
        positionMs: 3600000,
        durationMs: 4 * 3600000,
        updatedAt: DateTime(2026, 12, 3),
      ),
    );
    expect((await lib.twitchResume(key))?.positionMs, 3600000);
    final sources = await lib.twitchSources(
      key,
      reach: const {'1': TwitchSourceReach.lan},
    );
    expect(sources.map((s) => (s.route, s.playKey)), [
      (TwitchSourceRoute.online, key),
    ]);
    expect(sources.single.uri, isNull);
    expect(lib.twitchSources('movie:1'), throwsA(anything));
    await lib.close();
  });

  test('the watcher brings a new file into the library in under 5 s', () async {
    final lib = await RustLibrary.open(p.join(tmp.path, 'db', 'core.db'));
    addTearDown(lib.close);
    await addMedia(lib);
    final events = <CoreWatchEvent>[];
    final sub = lib.watchEvents.listen(events.add);
    addTearDown(sub.cancel);

    // The start-up scan.
    final firstEvent = lib.watchEvents.first;
    await lib.startWatching();
    final first = await firstEvent.timeout(const Duration(seconds: 30));
    expect(first.full, isTrue);
    expect(await lib.movies().first, hasLength(2));

    final appeared = lib.movies().firstWhere(
      (ms) => ms.any((m) => m.title == 'Arrival'),
    );
    final clock = Stopwatch()..start();
    media(root, 'Movies/Arrival (2016)/Arrival.2016.1080p.mkv', 9);
    await appeared.timeout(const Duration(seconds: 5));
    expect(clock.elapsed, lessThan(const Duration(seconds: 5)));
    expect(events.any((e) => !e.full && e.added > 0), isTrue);

    await lib.stopWatching();
  });

  // --- automatic recognition (LIB-024) --------------------------------------

  test('a scan killed before recognition is finished on the next start, '
      'with no manual scan', () async {
    final dbPath = p.join(tmp.path, 'db', 'core.db');
    final first = await RustLibrary.open(dbPath);
    await addMedia(first);
    await first.scan().last;
    expect(await first.movies().first, hasLength(2));
    await first.close();

    // What a kill between the listing and recognition leaves: files
    // without a parse or a match, and a scan that never ended.
    final raw = sqlite3.open(dbPath);
    raw
      ..execute('PRAGMA foreign_keys = ON')
      ..execute('DELETE FROM matches')
      ..execute('DELETE FROM parse_results')
      ..execute('UPDATE sources SET last_scan_finished_at_ms = NULL');
    raw.close();

    final lib = await RustLibrary.open(dbPath);
    addTearDown(lib.close);
    await lib.sources();
    expect(await lib.movies().first, isEmpty);
    // The watcher restarts without its start-up scan (as after a source
    // edit): the unfinished scan is redone anyway.
    final back = lib.movies().firstWhere((ms) => ms.length == 2);
    await lib.startWatching(scanOnStart: false);
    await back.timeout(const Duration(seconds: 30));
    final deadline = DateTime.now().add(const Duration(seconds: 30));
    var done = lib.recognitionStatus;
    while (done.lastCheck == null ||
        done.running ||
        done.unrecognizedFiles > 0 ||
        done.unfinishedScans > 0) {
      expect(DateTime.now().isBefore(deadline), isTrue, reason: '$done');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      done = lib.recognitionStatus;
    }
    expect(done.unfinishedScans, 0, reason: '$done');
    expect(done.lastCheck, isNotNull);
    expect(done.worksWaiting, 0, reason: 'no TMDB key: nothing to fetch');
    await lib.stopWatching();
  });

  test('checkNow lists the sources at once and brings a new file in', () async {
    final lib = await RustLibrary.open(p.join(tmp.path, 'db', 'core.db'));
    addTearDown(lib.close);
    await addMedia(lib);
    // Not watching: nothing to do.
    await lib.checkNow(minAge: Duration.zero);
    expect(lib.recognitionStatus.lastCheck, isNull);

    final started = lib.watchEvents.first;
    await lib.startWatching();
    await started.timeout(const Duration(seconds: 30));
    expect(lib.recognitionStatus.lastCheck, isNotNull);

    media(root, 'Movies/Arrival (2016)/Arrival.2016.1080p.mkv', 9);
    final checked = lib.watchEvents.firstWhere((e) => e.full);
    final appeared = lib.movies().firstWhere(
      (ms) => ms.any((m) => m.title == 'Arrival'),
    );
    await lib.checkNow(minAge: Duration.zero, networkBack: true);
    await checked.timeout(const Duration(seconds: 10));
    await appeared.timeout(const Duration(seconds: 10));
    await lib.stopWatching();
  });

  // --- openAppLibrary: the app's start (UI-024) -----------------------------

  /// A v0 database in [dataDir] with the media scanned and progress on The
  /// Matrix and the first Breaking Bad episode.
  Future<String> v0Library(String dataDir) async {
    final v0Path = p.join(dataDir, legacyV0DbFileName);
    final v0 = await Library.open(v0Path);
    await addMedia(v0);
    await v0.scan().drain<void>();
    final matrix = (await v0.movies().first).firstWhere(
      (m) => m.title == 'The Matrix',
    );
    final show = (await v0.shows().first).single;
    final ep1 = (await v0.episodes(show.id).first).first;
    for (final (id, pos) in [(matrix.id, 1000000), (ep1.id, 600000)]) {
      await v0.saveProgress(
        Progress(
          itemId: id,
          positionMs: pos,
          durationMs: 3000000,
          updatedAt: DateTime.fromMillisecondsSinceEpoch(5000),
        ),
      );
    }
    expect(await v0.tracks().first, hasLength(1));
    await v0.close();
    return v0Path;
  }

  test(
    'first start on the Rust core imports v0 and keeps it as a backup',
    () async {
      final dataDir = p.join(tmp.path, 'data');
      final v0Path = await v0Library(dataDir);
      final v0Bytes = File(v0Path).readAsBytesSync();

      final opened = await openAppLibrary(dataDir);
      expect(opened.onRustCore, isTrue);
      expect(opened.importedV0, isTrue);
      expect(opened.fallbackReason, isNull);
      final lib = opened.library;
      expect(lib, isA<RustLibrary>());
      expect(File(p.join(dataDir, coreDbFileName)).existsSync(), isTrue);

      // The v0 file is renamed, byte for byte, never deleted.
      expect(File(v0Path).existsSync(), isFalse);
      expect(File('$v0Path.v0.bak').readAsBytesSync(), v0Bytes);

      // Folders, works, progress.
      expect((await lib.sources()).single.path, root);
      expect((await lib.movies().first).map((m) => m.title), [
        'Inception',
        'The Matrix',
      ]);
      final show = (await lib.shows().first).single;
      expect(show.title, 'Breaking Bad');
      expect(await lib.episodes(show.id).first, hasLength(2));
      final cw = await lib.continueWatching().first;
      expect(cw.map((r) => (r.$1.kind, r.$2.positionMs)).toSet(), {
        (ItemKind.movie, 1000000),
        (ItemKind.episode, 600000),
      });
      expect(
        cw.firstWhere((r) => r.$1.kind == ItemKind.movie).$1.title,
        'The Matrix',
      );

      // Music: the import moves the file; its tags come with the scan the app
      // runs after an import.
      final events = await lib.scan().toList();
      expect(events.last.isDone, isTrue);
      expect(await lib.tracks().first, hasLength(1));
      expect(await lib.movies().first, hasLength(2));
      expect(await lib.continueWatching().first, hasLength(2));
      await lib.close();

      // Next start: nothing to import, the data is there.
      final next = await openAppLibrary(dataDir);
      expect((next.onRustCore, next.importedV0), (true, false));
      expect(await next.library.movies().first, hasLength(2));
      expect(await next.library.continueWatching().first, hasLength(2));
      expect(await next.library.tracks().first, hasLength(1));
      await next.library.close();
    },
  );

  // UI-076: what the opening leaves out must still come.
  test('a library closed in order is checked soon after it is open', () async {
    final dataDir = p.join(tmp.path, 'data');
    final first = await openAppLibrary(dataDir);
    expect(await (first.library as RustLibrary).checkpoint(), isTrue);
    await first.library.close();
    final copies = Directory(p.join(dataDir, 'backups'));
    bool copied() => copies.existsSync() && copies.listSync().isNotEmpty;
    expect(copied(), isFalse);

    RustLibrary.integrityCheckAfterOpen = const Duration(milliseconds: 200);
    addTearDown(
      () => RustLibrary.integrityCheckAfterOpen = const Duration(seconds: 10),
    );
    final lib = (await openAppLibrary(dataDir)).library;
    expect(copied(), isFalse, reason: 'nothing before the library is open');
    // The check found it healthy, so it has made the daily copy.
    for (var i = 0; i < 100 && !copied(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(copied(), isTrue);
    await lib.close();
  });

  test('an older v0 backup is never overwritten', () async {
    final dataDir = p.join(tmp.path, 'data');
    final v0Path = await v0Library(dataDir);
    File('$v0Path.v0.bak').writeAsStringSync('older backup');

    final opened = await openAppLibrary(dataDir);
    expect(opened.importedV0, isTrue);
    expect(File('$v0Path.v0.bak').readAsStringSync(), 'older backup');
    expect(File('$v0Path.v0.bak.1').existsSync(), isTrue);
    expect(newestLegacyV0Backup(v0Path), '$v0Path.v0.bak.1');
    expect(freeLegacyV0BackupPath(v0Path), '$v0Path.v0.bak.2');
    await opened.library.close();
  });

  test('falls back to v0 when the native core cannot be loaded', () async {
    final dataDir = p.join(tmp.path, 'data');
    final v0Path = await v0Library(dataDir);

    final opened = await openAppLibrary(
      dataDir,
      initCore: () async => throw ArgumentError('libpa_frb.so not found'),
    );
    expect(opened.onRustCore, isFalse);
    expect(opened.fallbackReason, isA<ArgumentError>());
    expect(opened.library, isNot(isA<RustLibrary>()));
    expect(File(v0Path).existsSync(), isTrue);
    expect(File(p.join(dataDir, coreDbFileName)).existsSync(), isFalse);
    expect(await opened.library.movies().first, hasLength(2));
    expect(await opened.library.continueWatching().first, hasLength(2));
    await opened.library.close();
  });

  group('BUG-078: an existing core database is never swapped for v0', () {
    /// A data folder whose core database has the library (v0 imported).
    Future<(String, List<int>)> coreLibrary() async {
      final dataDir = p.join(tmp.path, 'data');
      await v0Library(dataDir);
      await (await openAppLibrary(dataDir)).library.close();
      final core = File(p.join(dataDir, coreDbFileName));
      expect(core.existsSync(), isTrue);
      return (dataDir, core.readAsBytesSync());
    }

    test('a damaged core database fails after the retries', () async {
      final (dataDir, _) = await coreLibrary();
      File(p.join(dataDir, coreDbFileName)).writeAsStringSync('not a db');
      final v0Path = p.join(dataDir, legacyV0DbFileName);

      await expectLater(
        openAppLibrary(
          dataDir,
          retryDelays: const [Duration.zero, Duration.zero],
        ),
        throwsA(
          isA<LibraryOpenFailure>().having((f) => f.attempts, 'attempts', 3),
        ),
      );
      // No empty v0 library, the backup is where it was.
      expect(File(v0Path).existsSync(), isFalse);
      expect(File('$v0Path.v0.bak').existsSync(), isTrue);
    });

    test('a file busy for a moment opens on a retry', () async {
      final (dataDir, bytes) = await coreLibrary();
      final core = File(p.join(dataDir, coreDbFileName));
      core.writeAsStringSync('not a db');
      final freed = Future<void>.delayed(
        const Duration(milliseconds: 50),
        () => core.writeAsBytesSync(bytes),
      );

      final opened = await openAppLibrary(
        dataDir,
        retryDelays: const [Duration(milliseconds: 300)],
      );
      await freed;
      expect(opened.onRustCore, isTrue);
      expect(await opened.library.movies().first, hasLength(2));
      await opened.library.close();
    });

    test('no native core: an error, not an empty library', () async {
      final (dataDir, _) = await coreLibrary();
      await expectLater(
        openAppLibrary(
          dataDir,
          initCore: () async => throw ArgumentError('libpa_frb.so not found'),
          retryDelays: const [],
        ),
        throwsA(
          isA<LibraryOpenFailure>().having(
            (f) => f.cause,
            'cause',
            isA<ArgumentError>(),
          ),
        ),
      );
      expect(File(p.join(dataDir, legacyV0DbFileName)).existsSync(), isFalse);
    });

    test('«Восстановить» rebuilds the file and keeps the old one', () async {
      final (dataDir, _) = await coreLibrary();
      // Opened once on the latest schema: no copy from before an update.
      expect(await canRestorePreMigrationCopy(dataDir), isFalse);
      final kept = await repairAppLibrary(dataDir, LibraryRepairMode.rebuild);
      expect(File(kept).existsSync(), isTrue, reason: 'the old file is kept');
      expect(p.basename(kept), startsWith('$coreDbFileName.corrupt-'));

      final opened = await openAppLibrary(dataDir);
      expect(opened.onRustCore, isTrue);
      expect(await opened.library.movies().first, hasLength(2));
      expect(await opened.library.continueWatching().first, hasLength(2));
      await opened.library.close();
    });

    test('«Восстановить» without a copy from before an update fails', () async {
      final (dataDir, _) = await coreLibrary();
      await expectLater(
        repairAppLibrary(dataDir, LibraryRepairMode.preMigrationCopy),
        throwsA(anything),
      );
      final opened = await openAppLibrary(dataDir);
      expect(await opened.library.movies().first, hasLength(2));
      await opened.library.close();
    });
  });

  test('v0 fallback after a migration moves the backup back', () async {
    final dataDir = p.join(tmp.path, 'data');
    final v0Path = await v0Library(dataDir);
    await (await openAppLibrary(dataDir)).library.close();
    expect(File(v0Path).existsSync(), isFalse);

    final opened = await openAppLibrary(dataDir, rustCore: false);
    expect(opened.onRustCore, isFalse);
    expect(opened.fallbackReason, isNull);
    expect(File(v0Path).existsSync(), isTrue);
    expect(File('$v0Path.v0.bak').existsSync(), isFalse);
    expect(await opened.library.movies().first, hasLength(2));
    await opened.library.close();

    // Back on the core: the v0 file is imported again (nothing new) and
    // renamed again; the core data was kept.
    final again = await openAppLibrary(dataDir);
    expect((again.onRustCore, again.importedV0), (true, true));
    expect(File('$v0Path.v0.bak').existsSync(), isTrue);
    expect(await again.library.movies().first, hasLength(2));
    expect(await again.library.continueWatching().first, hasLength(2));
    await again.library.close();
  });

  test('metadata language is taken as is, without a reset', () async {
    final lib = await RustLibrary.open(':memory:');
    expect(lib.metadataLanguage, RustLibrary.defaultMetadataLanguage);
    await lib.setMetadataLanguage('en-US');
    expect(lib.metadataLanguage, 'en-US');
    await lib.setMetadataLanguage(' ');
    expect(lib.metadataLanguage, 'ru-RU');
    await lib.close();
  });

  test('show episodes in TMDB and absolute order (UI-010)', () async {
    media(root, 'TV/Breaking Bad/Season 2/Breaking.Bad.S02E01.720p.mkv', 6);
    final lib = await RustLibrary.open(p.join(tmp.path, 'db', 'core.db'));
    addTearDown(lib.close);
    await addMedia(lib);
    await lib.scan().toList();
    final show = (await lib.shows().first).single;

    final tmdb = await lib.showEpisodes(show.id).first;
    expect(tmdb.order, EpisodeOrder.tmdb);
    expect(tmdb.available, [EpisodeOrder.tmdb, EpisodeOrder.absolute]);
    expect(tmdb.seasons, [1, 2]);
    expect(tmdb.episodes.map((e) => (e.item.season, e.item.episode)), [
      (1, 1),
      (1, 2),
      (2, 1),
    ]);

    await lib.setEpisodeOrder(show.id, EpisodeOrder.absolute);
    final abs = await lib.showEpisodes(show.id).first;
    expect(abs.order, EpisodeOrder.absolute);
    expect(abs.seasons, [1]);
    expect(abs.episodes.map((e) => (e.item.episode, e.tmdbSeason)), [
      (1, 1),
      (2, 1),
      (3, 2),
    ]);
    expect(abs.episodes.every((e) => e.progress == null), isTrue);

    // Progress of an episode comes with it.
    await lib.saveProgress(
      Progress(
        itemId: abs.episodes.first.item.id,
        positionMs: 60000,
        durationMs: 3000000,
        updatedAt: DateTime.fromMillisecondsSinceEpoch(1000),
      ),
    );
    final after = await lib.showEpisodes(show.id).first;
    expect(after.episodes.first.progress?.positionMs, 60000);
    expect(after.episodes.first.unseen, isFalse);
    expect(after.episodes.last.unseen, isTrue);
  });

  test('marking a show watched at once asks for its achievements '
      '(BUG-731)', () async {
    final lib = await RustLibrary.open(p.join(tmp.path, 'db', 'core.db'));
    addTearDown(lib.close);
    await addMedia(lib);
    await lib.scan().drain<void>();
    await pumpEventQueue();
    final show = (await lib.shows().first).single;
    final ids = [for (final e in await lib.episodes(show.id).first) e.id];
    var due = 0;
    final sub = lib.achievementsDue.listen((_) => due++);
    addTearDown(sub.cancel);

    final marks = watchMarksOf(lib)!;
    expect(await marks.setWatchedMany(ids, watched: true), hasLength(2));
    await pumpEventQueue();
    expect(due, 1);
    // Nothing changed, or nothing was watched: nothing to earn.
    await marks.setWatchedMany(ids, watched: true);
    await marks.setWatchedMany(ids, watched: false);
    await pumpEventQueue();
    expect(due, 1);
  });

  test(
    'a burst of changes from another device does not hold up a show (BUG-115)',
    () async {
      final lib = await RustLibrary.open(
        ':memory:',
        metadataCacheDir: p.join(tmp.path, 'cache'),
      );
      await addMedia(lib);
      await lib.scan().drain<void>();
      final show = (await lib.shows().first).single;

      // The views of Home and the show page, all live.
      var reloads = 0;
      final subs = [
        for (final s in <Stream<Object?>>[
          lib.movies(),
          lib.shows(),
          lib.continueWatching(),
          lib.showEpisodes(show.id),
        ])
          s.listen((_) => reloads++),
      ];
      await pumpEventQueue();

      // A sync sends one event per change of the other device.
      reloads = 0;
      const changes = 500;
      for (var i = 0; i < changes; i++) {
        lib.notifyExternalChange();
      }
      final opened = await lib.showEpisodes(show.id).first;
      expect(opened.episodes, hasLength(2));
      for (var seen = -1; seen != reloads;) {
        seen = reloads;
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
      expect(reloads, lessThan(changes ~/ 10));

      // The last change is never lost: the views show it.
      final id = opened.episodes.first.item.id;
      await lib.core.saveProgress(
        itemId: id,
        positionMs: 60000,
        durationMs: 1400000,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
        watched: false,
      );
      final shown = lib
          .showEpisodes(show.id)
          .firstWhere((s) => s.episodes.first.progress?.positionMs == 60000);
      for (var i = 0; i < 20; i++) {
        lib.notifyExternalChange();
      }
      await shown.timeout(const Duration(seconds: 10));

      for (final s in subs) {
        await s.cancel();
      }
      await lib.close();
    },
  );
}
