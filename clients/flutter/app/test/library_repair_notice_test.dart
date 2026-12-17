// SPDX-License-Identifier: MPL-2.0
//
// LIB-030: a damaged library that mended itself says so once: on start (the
// folders are read again) and while the app runs. With
// KINOLUNE_SCREENSHOTS_DIR set the frames go there.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

final ru = lookupAppLocalizations(const Locale('ru'));

class _MendedLibrary extends FakeLibrary implements LibraryRepairs {
  _MendedLibrary([this.untold]);

  LibraryRepaired? untold;
  final events = StreamController<void>.broadcast();
  int scans = 0;

  @override
  Stream<void> get repairs => events.stream;

  @override
  LibraryRepaired? takeRepair() {
    final r = untold;
    untold = null;
    return r;
  }

  @override
  Stream<ScanProgress> scan({String? sourceId}) {
    scans++;
    return super.scan(sourceId: sourceId);
  }
}

Future<AppServices> _app(
  WidgetTester t,
  _MendedLibrary library, {
  LibraryRepaired Function(DateTime now)? onStart,
  FormFactor ff = FormFactor.desktop,
  Size size = const Size(1280, 800),
  double dpr = 1,
}) async {
  setSurface(t, size, dpr: dpr);
  await library.addSource(
    const MediaSource(
      id: 'src-1',
      kind: SourceKind.localFolder,
      name: 'Films',
      path: '/media',
    ),
  );
  final s = await demoServices(library: library);
  s.locale.value = const Locale('ru');
  if (onStart != null) library.untold = onStart(s.clock());
  // The fake is empty: without this the first start covers the app.
  await s.completeOnboarding();
  await t.pumpWidget(testApp(s, formFactor: ff));
  await settle(t);
  return s;
}

void main() {
  setUpAll(loadAppFonts);

  final card = find.byKey(const ValueKey('in-app-notice'));

  testWidgets('a rollback on start is told with the age of the copy, and the '
      'folders are read again', (t) async {
    final library = _MendedLibrary();
    final s = await _app(
      t,
      library,
      onStart: (now) => LibraryRepaired(
        restoredFrom: now.subtract(const Duration(hours: 3, minutes: 5)),
      ),
    );
    expect(card, findsOneWidget);
    expect(find.text(ru.libraryRepairedTitle), findsOneWidget);
    expect(
      find.text(ru.libraryRepairedFromCopy(ru.sourcesAgoHours(3))),
      findsOneWidget,
    );
    expect(library.scans, 1, reason: 'the folders are read again');
    await capture(t, 'lib-030-desktop');
    s.notices.dismiss();
    await settle(t);
    // The scan may have news of its own; this one is told once.
    expect(find.text(ru.libraryRepairedTitle), findsNothing);
  });

  testWidgets('a repair while the app runs is told; nothing lost, nothing '
      'frightening', (t) async {
    final library = _MendedLibrary();
    await _app(t, library);
    expect(card, findsNothing);
    final before = library.scans;
    library.untold = const LibraryRepaired();
    library.events.add(null);
    await settle(t);
    expect(find.text(ru.libraryRepairedWhole), findsOneWidget);
    expect(library.scans, before, reason: 'the library scans by itself then');
  });

  testWidgets('lost marks without a copy are said honestly, on a phone', (
    t,
  ) async {
    final library = _MendedLibrary(const LibraryRepaired(userDataLost: true));
    await _app(
      t,
      library,
      ff: FormFactor.phone,
      size: const Size(390, 844),
      dpr: 2,
    );
    expect(find.text(ru.libraryRepairedWithLoss), findsOneWidget);
    await capture(t, 'lib-030-phone');
  });
}
