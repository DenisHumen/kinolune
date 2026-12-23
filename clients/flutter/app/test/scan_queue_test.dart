// SPDX-License-Identifier: MPL-2.0
//
// BUG-228: a source added while another scan runs is scanned after it.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';

import 'support/test_app.dart';

/// Scans one source at a time, each until the test lets it go.
class _Library extends FakeLibrary {
  final started = <String?>[];
  final _gates = <Completer<void>>[];

  void finish() => _gates.removeAt(0).complete();

  @override
  Stream<ScanProgress> scan({String? sourceId}) async* {
    started.add(sourceId);
    final gate = Completer<void>();
    _gates.add(gate);
    yield ScanProgress(phase: ScanPhase.scanning, sourceId: sourceId);
    await gate.future;
    yield ScanProgress(phase: ScanPhase.done, sourceId: sourceId);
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
}
