// SPDX-License-Identifier: MPL-2.0
// DSN-018 through RustLibrary on the real native core: recording, the row
// with its reason, undo, clearing. The rules themselves are tested in
// core/crates/pa-catalog/tests/for_you.rs.

import 'dart:io';

import 'package:pa_library/pa_library.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'native_library.dart';

void main() {
  late Directory tmp;
  late RustLibrary lib;
  late List<LibraryItem> movies;
  const film = Duration(minutes: 90);

  setUpAll(() async {
    await RustLibrary.ensureInitialized(
      externalLibrary: openBuiltCoreLibrary(),
    );
  });

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('pa_for_you_');
    final root = p.join(tmp.path, 'media');
    for (var i = 0; i < 6; i++) {
      final f = File(p.join(root, 'Film $i (200$i)', 'Film.$i.200$i.mkv'));
      f.parent.createSync(recursive: true);
      f.writeAsBytesSync(List.generate(150000, (b) => (b * 31 + i) & 0xff));
    }
    lib = await RustLibrary.open(p.join(tmp.path, 'db', 'core.db'));
    await lib.addSource(
      MediaSource(
        id: '',
        kind: SourceKind.localFolder,
        name: 'Media',
        path: root,
      ),
    );
    await lib.scan().toList();
    movies = await lib.movies().first;
    expect(movies, hasLength(6));
  });

  tearDown(() async {
    await lib.close();
    tmp.deleteSync(recursive: true);
  });

  Future<void> watch(String id, DateTime at) async {
    final play = await lib.watchBegin(id, Duration.zero, at: at);
    expect(play, isNotNull);
    final half = film ~/ 2;
    expect(await lib.watchReport(play!, half, film, at: at.add(half)), isTrue);
    await lib.watchEnd(play, film, film, at: at.add(film));
  }

  test('nothing is recorded until the app switches it on', () async {
    final id = movies.first.id;
    expect(await lib.watchBegin(id, Duration.zero), isNull);
    expect(await lib.notInterested(id), isFalse);
    expect((await lib.forYou(language: 'ru')).items, isEmpty);
    expect((await lib.recommendationsState()).viewings, 0);
    expect(Directory(p.join(tmp.path, 'db', 'taste')).existsSync(), isFalse);
  });

  test('records, puts away, takes back and forgets', () async {
    await lib.setRecommendations(enabled: true);
    final start = DateTime.now().subtract(const Duration(days: 10));
    await watch(movies[0].id, start);
    await watch(movies[1].id, start.add(const Duration(days: 1)));
    var state = await lib.recommendationsState();
    expect(state.viewings, 2);
    expect(state.since!.millisecondsSinceEpoch, start.millisecondsSinceEpoch);

    expect(await lib.notInterested(movies[2].id, similar: true), isTrue);
    await lib.forYouShown([movies[3].id]);
    expect((await lib.recommendationsState()).hidden, 1);
    expect(await lib.interestedAgain(movies[2].id), isTrue);
    expect(await lib.interestedAgainAll(), 0);

    await lib.clearRecommendations();
    state = await lib.recommendationsState();
    expect((state.viewings, state.since, state.hidden), (0, null, 0));
  });

  test('a reason does not print what it is about', () {
    const r = ForYouReason(ForYouReasonKind.becauseOf, name: 'Secret film');
    expect('$r', isNot(contains('Secret')));
  });
}
