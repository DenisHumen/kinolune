// SPDX-License-Identifier: MPL-2.0
//
// BUG-228: a source added while another scan runs is scanned after it.
// BUG-422: one corrected during its own scan is scanned again.
// BUG-454: a scan that failed says so in the row of its source.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/settings_screen.dart';
import 'package:kinolune/screens/sources_screen.dart';
import 'package:kinolune/sources/availability.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/widgets/k_waiting.dart';
import 'package:material_ui/material_ui.dart';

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

/// One source of it cannot be opened at all.
class _Broken extends FakeLibrary {
  String? off;
  final started = <String?>[];

  @override
  Stream<ScanProgress> scan({String? sourceId}) async* {
    started.add(sourceId);
    if (sourceId == off) throw StateError('connection refused');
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

  test('a source removed during its scan leaves no error (BUG-732)', () async {
    final library = _Library();
    final services = await demoServices(empty: true, library: library);
    final nas = await services.createSource(
      const SourceDraft(
        type: SourceType.webdav,
        name: 'NAS',
        address: 'http://192.168.1.20:8080/dav/',
      ),
    );
    unawaited(services.scan(sourceId: nas.id));
    await pumpEventQueue();
    await services.deleteSource(nas.id);
    library
      ..error = 'source not found'
      ..finish();
    await pumpEventQueue();
    expect(services.scanning, isFalse);
    expect(services.scanProgress?.error, isNull);
    expect(services.sessionScans, isEmpty);
  });

  testWidgets('a running scan of one source holds no other (BUG-732)', (
    t,
  ) async {
    setSurface(t, const Size(1280, 900));
    final en = lookupAppLocalizations(const Locale('en'));
    final library = _Library();
    final services = await demoServices(empty: true, library: library);
    Future<String> add(String name, int host) async =>
        (await services.createSource(
          SourceDraft(
            type: SourceType.webdav,
            name: name,
            address: 'http://192.168.1.$host/dav/',
          ),
        )).id;
    final busy = await add('Busy', 20);
    final other = await add('Other', 21);
    await t.pumpWidget(testApp(services));
    await settle(t, 4);
    unawaited(
      t
          .state<NavigatorState>(find.byType(Navigator).first)
          .push(MaterialPageRoute<void>(builder: (_) => const SourcesScreen())),
    );
    await settle(t, 6);
    unawaited(services.scan(sourceId: busy));
    await settle(t, 2);

    await t.tap(find.byKey(ValueKey('source-more-$other')));
    await settle(t, 6);
    await t.tap(find.byKey(const ValueKey('source-menu-rescan')));
    await settle(t, 6);
    expect(find.text(en.sourcesScanQueued), findsOneWidget);
    // And the one being scanned can go.
    await t.tap(find.byKey(ValueKey('source-more-$busy')));
    await settle(t, 6);
    await t.tap(find.byKey(const ValueKey('source-menu-remove')));
    await settle(t, 6);
    await t.tap(find.byKey(const ValueKey('long-press-menu-confirm-ok')));
    await settle(t, 6);
    expect(services.managedSources.map((s) => s.id), [other]);
    library.finish();
    await settle(t, 4);
    expect(library.started, [busy, other]);
    library.finish();
    await settle(t, 4);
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

  test('a source that cannot be opened does not stop the others', () async {
    final library = _Broken();
    final services = await demoServices(empty: true, library: library);
    for (final name in ['off', 'on']) {
      await services.createSource(
        SourceDraft(
          type: SourceType.webdav,
          name: name,
          address: 'http://192.168.1.20:8080/$name/',
        ),
      );
    }
    final [off, on] = services.managedSources;
    library.off = off.id;
    await services.scan();
    expect(library.started, [off.id, on.id]);
    expect(services.sessionScans[off.id]!.error, contains('refused'));
    expect(services.sessionScans[on.id]!.error, isNull);
    expect(services.scanProgress?.error, contains('off: '));
  });

  testWidgets('a failed scan is told in the row of its source', (t) async {
    setSurface(t, const Size(390, 844));
    final en = lookupAppLocalizations(const Locale('en'));
    final library = _Library();
    final monitor = FakeAvailability();
    final services = await demoServices(
      empty: true,
      library: library,
      availability: monitor,
    );
    final nas = await services.createSource(
      const SourceDraft(
        type: SourceType.webdav,
        name: 'NAS',
        address: 'http://192.168.1.20:8080/dav/',
      ),
    );
    void seen(Availability status, {DateTime? since}) => monitor.targets = [
      TargetAvailability(
        id: 'source:${nas.id}',
        kind: 'webdav',
        name: 'NAS',
        status: status,
        since: since,
      ),
    ];
    seen(Availability.available);
    await t.pumpWidget(testApp(services, formFactor: FormFactor.phone));
    await settle(t, 4);
    unawaited(
      t
          .state<NavigatorState>(find.byType(Navigator).first)
          .push(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: SettingsScreen()),
            ),
          ),
    );
    await settle(t, 6);
    await openSettingsGroup(t, 'library');
    await settle(t, 6);
    final scan = find.byTooltip(en.settingsScanSource);
    await t.tap(scan);
    await settle(t, 2);
    expect(
      find.descendant(of: scan, matching: find.byType(KWaiting)),
      findsOneWidget,
    );
    library
      ..error = 'connection refused'
      ..finish();
    await settle(t, 4);
    // Its port answers all the same: the reason is told.
    expect(find.text(en.sourcesErrorUnreachable), findsOneWidget);
    // The monitor's old word is asked again.
    expect(monitor.retried, ['source:${nas.id}']);
    seen(Availability.unavailable);
    await settle(t, 2);
    expect(find.text(en.sourcesErrorUnreachable), findsOneWidget);
    // It is back: the reason goes by itself.
    seen(
      Availability.available,
      since: DateTime.now().add(const Duration(seconds: 1)),
    );
    await settle(t, 2);
    expect(find.text(en.sourcesErrorUnreachable), findsNothing);
    // Its status is seen, whatever kind of server it is.
    expect(
      find.byKey(ValueKey('availability-dot-source:${nas.id}')),
      findsOneWidget,
    );
    // Removing it says what else goes, as on the page of the sources.
    await t.tap(find.byTooltip(en.settingsRemoveSource));
    await settle(t, 4);
    expect(find.textContaining(en.sourcesRemoveDownloads), findsOneWidget);
    await t.tap(find.text(en.settingsRemove));
    await settle(t, 4);
    expect(services.managedSources, isEmpty);
  });
}
