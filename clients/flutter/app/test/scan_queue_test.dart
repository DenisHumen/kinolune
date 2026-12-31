// SPDX-License-Identifier: MPL-2.0
//
// BUG-228: a source added while another scan runs is scanned after it.
// BUG-422: one corrected during its own scan is scanned again.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/sources/source_manager.dart';

import 'support/test_app.dart';

/// Scans one source at a time, each until the test lets it go.
class _Library extends FakeLibrary {
  final started = <String?>[];
  final _gates = <Completer<void>>[];

  void finish() => _gates.removeAt(0).complete();

  /// How the scans that end from now on fail.
  String? error;

  @override
  Stream<ScanProgress> scan({String? sourceId}) async* {
    started.add(sourceId);
    final gate = Completer<void>();
    _gates.add(gate);
    yield ScanProgress(phase: ScanPhase.scanning, sourceId: sourceId);
    await gate.future;
    yield ScanProgress(phase: ScanPhase.done, sourceId: sourceId, error: error);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('sources asked for during a scan wait for their turn', () async {
    final library = _Library();
    final services = await demoServices(empty: true, library: library);
    Future<String> add(String name) async => (await services.addSource(
      MediaSource(
        id: '',
        kind: SourceKind.localFolder,
        name: name,
        path: '/$name',
      ),
    )).id;
    Future<void> turn() => Future<void>.delayed(Duration.zero);

    final films = await add('films');
    unawaited(services.scan(sourceId: films));
    await turn();

    final shows = await add('shows');
    final gone = await add('gone');
    final music = await add('music');
    for (final id in [shows, gone, music, shows, films]) {
      unawaited(services.scan(sourceId: id));
    }
    await services.removeSource(gone);
    await turn();
    // One at a time; the running one is not asked for again.
    expect(library.started, [films]);

    library.finish();
    await pumpEventQueue();
    expect(library.started, [films, shows]);
    library.finish();
    await pumpEventQueue();
    expect(library.started, [films, shows, music]);
    expect(services.scanning, isTrue);
    library.finish();
    await pumpEventQueue();
    expect(services.scanning, isFalse);
    expect(library.started, hasLength(3));
  });

  test('a source corrected during its scan is scanned again', () async {
    final library = _Library();
    final services = await demoServices(empty: true, library: library);
    final nas = await services.createSource(
      const SourceDraft(
        type: SourceType.webdav,
        name: 'NAS',
        address: 'http://192.168.1.20:8080/dav/',
        username: 'anna',
        password: 'old',
      ),
    );
    unawaited(services.scan(sourceId: nas.id));
    await pumpEventQueue();
    expect(library.started, [nas.id]);

    // Only the name: the scan that runs is as good as another.
    await services.updateSource(nas.id, draftOf(nas, name: 'Films'));
    // The new password, from whichever form; the form may ask for a scan too.
    await services.updateSource(nas.id, draftOf(nas, password: 'new'));
    unawaited(services.scan(sourceId: nas.id));
    await pumpEventQueue();
    expect(library.started, [nas.id]);

    library.error = 'wrong password';
    library.finish();
    await pumpEventQueue();
    // The failure of the old password is not told.
    expect(library.started, [nas.id, nas.id]);
    expect(services.sessionScans[nas.id], isNull);
    expect(services.scanProgress?.error, isNull);

    library.error = null;
    library.finish();
    await pumpEventQueue();
    expect(library.started, hasLength(2));
    expect(services.scanning, isFalse);
    expect(services.sessionScans[nas.id]!.error, isNull);

    // Not being scanned: a new password is tried at once.
    await services.updateSource(nas.id, draftOf(nas, password: 'newer'));
    await pumpEventQueue();
    expect(library.started, hasLength(3));
    library.finish();
    await pumpEventQueue();
  });

  test('a source out of the library is not read into it (BUG-474)', () async {
    final library = _Library();
    final services = await demoServices(empty: true, library: library);
    final films = await services.createSource(
      const SourceDraft(
        type: SourceType.local,
        name: 'Films',
        address: 'file:///storage/films',
      ),
    );
    SourceDraft draft({required bool inLibrary, String name = 'Films'}) =>
        SourceDraft(
          type: SourceType.local,
          name: name,
          address: '/storage/films',
          scanIntoLibrary: inLibrary,
        );

    // The form writes the same folder without "file://".
    await services.updateSource(films.id, draft(inLibrary: true, name: 'My'));
    await services.updateSource(films.id, draft(inLibrary: false));
    await pumpEventQueue();
    expect(library.started, isEmpty);

    await services.updateSource(films.id, draft(inLibrary: true));
    await pumpEventQueue();
    expect(library.started, [films.id]);
    library.finish();
    await pumpEventQueue();
  });
}
