// SPDX-License-Identifier: MPL-2.0
//
// Screenshots of the screens brought to the v2 style after the redesign
// (DSN-030 polish) on a phone (390×844), a desktop (1440×900) and a TV
// (960×540 logical, 1920×1080 pixels): the first run, «Кто смотрит?» and
// the profiles, the sources with a confirmation dialog, a toast with
// «Отменить», personal media, the audiobook player with its chapters and
// an in-app notice. Demo data only. Nothing is asserted beyond the screens
// building: the images go to $KINOLUNE_SCREENSHOTS_DIR when it is set
// (docs/qa/redesign-2026-12-09/polish/), otherwise the test only renders
// them. The same file runs on the code before the change for the «before»
// pictures, so it only uses what both have.
//   KINOLUNE_SCREENSHOTS_DIR=/tmp/shots flutter test test/polish_v2_screenshots_test.dart

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_personal_media.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/notices/in_app_notices.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/sources_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/artwork.dart' show kDemoArtScheme;
import 'package:kinolune/widgets/undo_snack.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaAmbientLight, PaAmbientMode;
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

final ru = lookupAppLocalizations(const Locale('ru'));

Future<void> _tap(WidgetTester t, Finder f, [int frames = 10]) async {
  await t.ensureVisible(f.first);
  await settle(t, 2);
  await t.tap(f.first);
  await settle(t, frames);
}

Finder _keyStarts(String prefix) => find.byWidgetPredicate(
  (w) =>
      w.key is ValueKey<String> &&
      (w.key! as ValueKey<String>).value.startsWith(prefix),
);

Future<AppServices> _ru(Future<AppServices> s) async {
  final services = await s;
  await services.setLocale(const Locale('ru'));
  return services;
}

const _min = 60000;

Future<AppServices> _audiobooks() {
  final library = FakeLibrary.demo(scanStepDelay: Duration.zero);
  library.audiobookList.value = [
    Audiobook(
      key: 'file:aaaa',
      title: 'Дом у маяка',
      author: 'Анна Северова',
      sourceId: 1,
      relPath: 'Аудиокниги/Дом у маяка',
      coverUri: '${kDemoArtScheme}album',
      durationMs: 120 * _min,
      parts: [
        for (var n = 1; n <= 3; n++)
          LibraryItem(
            id: 't$n',
            kind: ItemKind.track,
            title: 'Часть $n',
            posterUrl: '${kDemoArtScheme}album',
            filePath: '/media/book/0$n.mp3',
            durationMs: 40 * _min,
          ),
      ],
      chapters: [
        for (var n = 0; n < 3; n++)
          BookChapter(
            title: 'Глава ${n + 1}',
            part: n,
            startMs: 0,
            bookStartMs: n * 40 * _min,
            durationMs: 40 * _min,
          ),
      ],
      progress: BookProgress(
        positionMs: 40 * _min,
        durationMs: 120 * _min,
        updatedAt: DateTime(2026, 11, 14, 19),
      ),
    ),
  ];
  return demoServices(
    library: library,
    engineFactory: ({bool video = true}) =>
        FakePlayerEngine(loadedDuration: const Duration(minutes: 40)),
  );
}

void main() {
  setUpAll(loadAppFonts);
  // The ambient light is part of the look (off in the other tests).
  setUp(() => PaAmbientLight.forceMode = PaAmbientMode.still);
  tearDown(() => PaAmbientLight.forceMode = PaAmbientMode.off);

  final targets = <(String, FormFactor, Size, double)>[
    ('phone', FormFactor.phone, const Size(390, 844), 1),
    ('desktop', FormFactor.desktop, const Size(1440, 900), 1),
    ('tv', FormFactor.tv, const Size(960, 540), 2),
  ];

  for (final (name, ff, size, dpr) in targets) {
    Future<void> start(
      WidgetTester t,
      AppServices s, [
      Section section = Section.home,
    ]) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(testApp(s, formFactor: ff, section: section));
      await settle(t, 20);
    }

    Future<void> end(WidgetTester t) async {
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    }

    testWidgets('onboarding, $name', (t) async {
      final s = await _ru(demoServices(empty: true, discovery: demoDiscovery));
      await start(t, s);
      await capture(t, 'onboarding-welcome-$name');
      await _tap(t, find.byKey(const ValueKey('onboarding-next')), 30);
      await capture(t, 'onboarding-sources-$name');
      await end(t);
    });

    testWidgets('profiles, $name', (t) async {
      final p = MemoryPreferences();
      final s = await _ru(
        demoServices(preferences: p, profiles: FakeProfiles.demo()),
      );
      await start(t, s);
      await capture(t, 'profile-picker-$name');
      await end(t);
    });

    testWidgets('sources, $name', (t) async {
      final s = await _ru(demoServices());
      await start(t, s);
      final nav = Navigator.of(t.element(find.byType(AppShell)));
      unawaited(
        nav.push(
          MaterialPageRoute<void>(
            builder: (_) => const SourcesScreen(checkOnOpen: false),
          ),
        ),
      );
      await settle(t, 20);
      await capture(t, 'sources-$name');
      // The other actions: behind «Ещё» after v2, on the card before.
      final more = _keyStarts('source-more-');
      if (more.evaluate().isNotEmpty) {
        await _tap(t, more, 12);
        await capture(t, 'sources-menu-$name');
      }
      await _tap(t, find.text(ru.settingsRemove), 12);
      await capture(t, 'dialog-remove-$name');
      await end(t);
    });

    testWidgets('toast, $name', (t) async {
      final s = await _ru(demoServices());
      await start(t, s);
      final messenger = ScaffoldMessenger.of(t.element(find.byType(AppShell)));
      unawaited(
        showUndoSnack(
          messenger,
          message: ru.personalMovedBack,
          undoLabel: ru.commonUndo,
        ),
      );
      await settle(t, 8);
      await capture(t, 'toast-undo-$name');
      messenger.hideCurrentSnackBar();
      await end(t);
    });

    testWidgets('notice, $name', (t) async {
      final s = await _ru(demoServices());
      await start(t, s);
      s.notices.post(
        InAppNotice(
          id: 'polish-demo',
          kind: InAppNoticeKind.download,
          title: (l) => l.personalMovedBack,
          onAction: (_) {},
        ),
      );
      await settle(t, 12);
      await capture(t, 'notice-$name');
      await end(t);
    });

    testWidgets('personal, $name', (t) async {
      final s = await _ru(demoServices(personal: FakePersonalMedia.demo()));
      await start(t, s, Section.personal);
      await capture(t, 'personal-$name');
      await end(t);
    });

    testWidgets('audiobook player, $name', (t) async {
      final s = await _ru(_audiobooks());
      await start(t, s, Section.audiobooks);
      await _tap(t, find.byKey(const ValueKey('audiobook-card-0')), 12);
      await _tap(t, find.byKey(const ValueKey('audiobook-listen')), 16);
      await capture(t, 'book-player-$name');
      await _tap(t, find.byKey(const ValueKey('book-speed')), 12);
      await capture(t, 'book-speed-sheet-$name');
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(t, 8);
      s.music.pause();
      await end(t);
    });
  }
}
