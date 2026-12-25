// SPDX-License-Identifier: MPL-2.0
//
// UI-076: a card is drawn while the folder of its film is still being read
// (a slow drive), and once more when the picture is found.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/widgets/local_pictures.dart';
import 'package:material_ui/material_ui.dart';

/// The pictures of a drive that answers when the test says so.
class _SlowDrive extends FakeLibrary implements LibraryLocalPictures {
  final _found = StreamController<String>.broadcast(sync: true);
  final pictures = <String, String>{};
  final asked = <String, int>{};

  void answer(String folder, String picture) {
    pictures[folder] = picture;
    _found.add(folder);
  }

  @override
  Stream<String> get picturesFound => _found.stream;
}

class _Film extends LibraryItem {
  const _Film(this.drive, this.folder, {super.title = 'Film'})
    : super(id: folder, kind: ItemKind.movie, filePath: '$folder/film.mkv');

  final _SlowDrive drive;
  final String folder;

  @override
  String? get posterFolder => folder;

  @override
  String? get posterUrl {
    drive.asked.update(folder, (n) => n + 1, ifAbsent: () => 1);
    return drive.pictures[folder];
  }

  @override
  Future<String?> findPoster() async {
    while (!drive.pictures.containsKey(folder)) {
      await drive.picturesFound.first;
    }
    return drive.pictures[folder];
  }
}

void main() {
  testWidgets('only the cards whose picture was found are built again', (
    t,
  ) async {
    final drive = _SlowDrive();
    final a = _Film(drive, 'a'), b = _Film(drive, 'b');
    final builds = <String, int>{};
    var told = 0;
    Widget card(_Film f) => Builder(
      builder: (context) {
        builds.update(f.id, (n) => n + 1, ifAbsent: () => 1);
        return Text(
          '${f.id}: ${posterOf(context, f) ?? 'none'}',
          textDirection: TextDirection.ltr,
        );
      },
    );
    await t.pumpWidget(
      LocalPictures(
        library: drive,
        onFound: () => told++,
        child: Column(children: [card(a), card(b)]),
      ),
    );
    expect(find.text('a: none'), findsOneWidget);

    drive.answer('a', 'file:///a/poster.jpg');
    await t.pump();
    expect(find.text('a: file:///a/poster.jpg'), findsOneWidget);
    expect(builds, {'a': 2, 'b': 1});

    // Many at once cost one build.
    drive
      ..answer('b', 'file:///b/old.jpg')
      ..answer('a', 'file:///a/new.jpg')
      ..answer('b', 'file:///b/new.jpg');
    await t.pump();
    expect(find.text('a: file:///a/new.jpg'), findsOneWidget);
    expect(find.text('b: file:///b/new.jpg'), findsOneWidget);
    expect(builds, {'a': 3, 'b': 2});
    expect(told, 2);

    // A drive of a card nobody shows builds nothing.
    drive.answer('c', 'file:///c.jpg');
    await t.pump();
    expect(builds, {'a': 3, 'b': 2});
  });

  test('comparing items looks for no picture', () {
    final drive = _SlowDrive();
    expect(_Film(drive, 'a'), _Film(drive, 'a'));
    expect(_Film(drive, 'a').hashCode, _Film(drive, 'a').hashCode);
    expect({_Film(drive, 'a'), _Film(drive, 'a')}, hasLength(1));
    expect(drive.asked, isEmpty);
  });

  testWidgets('who needs the picture once waits, but not for ever', (t) async {
    final drive = _SlowDrive();
    var done = 0;
    unawaited(findPosters([_Film(drive, 'a')]).then((_) => done++));
    unawaited(findPosters([_Film(drive, 'gone')]).then((_) => done++));
    unawaited(findPosters([null]).then((_) => done++));
    await t.pump();
    expect(done, 1, reason: 'nothing to look for');
    drive.answer('a', 'file:///a/poster.jpg');
    await t.pump();
    expect(done, 2);
    await t.pump(const Duration(seconds: 5));
    expect(done, 3);
  });
}
