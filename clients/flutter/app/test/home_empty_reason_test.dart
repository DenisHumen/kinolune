// SPDX-License-Identifier: MPL-2.0
//
// BUG-683: Home without films says what is the matter with the folder that
// was added, not «show a folder» once more.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/image_cache_control.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/discovery.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

final _en = lookupAppLocalizations(const Locale('en'));

/// A folder whose scan tells only what the test says.
class _Folder extends FakeLibrary {
  _Folder() : super(scanStepDelay: Duration.zero);

  final events = StreamController<ScanProgress>.broadcast();

  @override
  Stream<ScanProgress> scan({String? sourceId}) => events.stream;
}

Future<(AppServices, _Folder)> _open(
  WidgetTester t, {
  FormFactor ff = FormFactor.phone,
  Size size = const Size(390, 844),
  List<String> names = const ['NAS'],
  Section section = Section.home,
}) async {
  final library = _Folder();
  final s = AppServices(
    library: library,
    secureStore: MemorySecureStore(),
    preferences: MemoryPreferences()
      ..values[Preferences.onboardingDone] = 'true',
    playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
    sourceManager: FakeSourceManager(library),
    discovery: const StaticSourceDiscovery([]),
    sync: FakeDeviceSync.demo(),
    clock: () => demoNow,
    imageCache: demoImageCache(),
  );
  await s.init();
  for (final n in names) {
    await s.createSource(
      SourceDraft(type: SourceType.smb, name: n, address: 'smb://$n/media'),
    );
  }
  setSurface(t, size);
  await t.pumpWidget(testApp(s, formFactor: ff, section: section));
  await settle(t);
  return (s, library);
}

/// One scan of everything; it ends with [last].
Future<void> _scan(
  WidgetTester t,
  AppServices s,
  _Folder library,
  ScanProgress last,
) async {
  unawaited(s.scan(sourceId: s.managedSources.first.id));
  await settle(t, 3);
  expect(find.text(_en.homeEmptySearching), findsOneWidget);
  library.events.add(last);
  await library.events.close();
  await settle(t);
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('before the first look nothing is claimed', (t) async {
    await _open(t);
    expect(find.text(_en.homeEmptyTitle), findsOneWidget);
  });

  for (final (ff, size) in [
    (FormFactor.phone, const Size(390, 844)),
    (FormFactor.desktop, const Size(1280, 800)),
  ]) {
    testWidgets('$ff: a server that does not open: which one, why, and the way '
        'to it', (t) async {
      final (s, library) = await _open(t, ff: ff, size: size);
      await _scan(
        t,
        s,
        library,
        const ScanProgress(
          phase: ScanPhase.done,
          error: 'authentication failed',
        ),
      );
      expect(find.text(_en.homeEmptyTitle), findsNothing);
      expect(find.text(_en.homeEmptyTrouble('NAS')), findsOneWidget);
      expect(find.text(_en.sourcesErrorAuth), findsOneWidget);
      await capture(t, 'home-empty-trouble-${ff.name}');
      await t.tap(find.byKey(const ValueKey('home-open-sources')));
      await settle(t);
      expect(
        find.byKey(ValueKey('source-browse-${s.managedSources.single.id}')),
        findsOneWidget,
      );
    });
  }

  testWidgets('a folder without films: its name and what to do', (t) async {
    final (s, library) = await _open(t);
    await _scan(t, s, library, const ScanProgress(phase: ScanPhase.done));
    expect(find.text(_en.homeEmptyNothing('NAS')), findsOneWidget);
    expect(find.text(_en.homeEmptyNothingHint), findsOneWidget);
    expect(find.byKey(const ValueKey('home-open-sources')), findsNothing);
    await capture(t, 'home-empty-nothing');
  });

  testWidgets('the library says that the films are on their way (BUG-719)', (
    t,
  ) async {
    final (s, library) = await _open(t, section: Section.movies);
    expect(find.text(_en.libraryNoMovies), findsOneWidget);
    unawaited(s.scan(sourceId: s.managedSources.single.id));
    await settle(t, 3);
    expect(find.text(_en.homeEmptySearching), findsOneWidget);
    expect(find.text(_en.libraryNoMovies), findsNothing);
    expect(find.byKey(const ValueKey('library-find-sources')), findsNothing);
    library.events.add(
      const ScanProgress(phase: ScanPhase.done, error: 'authentication failed'),
    );
    await library.events.close();
    await settle(t);
    expect(find.text(_en.homeEmptyTrouble('NAS')), findsOneWidget);
  });
}
