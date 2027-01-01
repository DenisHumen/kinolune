// SPDX-License-Identifier: MPL-2.0
//
// BUG-355: the card «Новое в медиатеке» leaves the buttons of «Файлы» and of
// the file browser free: it stands at the bottom there, and the lists scroll
// clear of it. Everywhere else, and on a TV, it stays at the top. With
// KINOLUNE_SCREENSHOTS_DIR set the frames are written.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_source_files.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/features/music/music_queue_store.dart';
import 'package:kinolune/files/files_screen.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/notices/in_app_notices.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/file_browser_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

Finder _key(String k) => find.byKey(ValueKey(k));
final _card = _key('in-app-notice');

final _notice = InAppNotice(
  id: 'library-1',
  kind: InAppNoticeKind.library,
  title: (l) => l.noticeNewInLibrary,
  duration: const Duration(minutes: 5),
  media: [
    NoticeMedia(
      item: const LibraryItem(
        id: 'm-new',
        kind: ItemKind.movie,
        title: 'New Film', // l10n-ignore
        overview: 'Two lines of an overview that says something.',
        filePath: '/media/new.mkv',
      ),
      onOpen: (_) {},
    ),
  ],
);

class _Manager extends FakeSourceManager {
  _Manager(super.library) : super(numericIds: true);
}

/// The app with a source of 30 folders and a notice.
Future<(AppServices, ManagedSource)> _app(
  WidgetTester t,
  FormFactor ff,
  Size size,
) async {
  setSurface(t, size);
  final files = FakeSourceFiles();
  final s = await demoServices(sourceManager: _Manager.new, files: files);
  final source = await s.createSource(
    const SourceDraft(
      type: SourceType.smb,
      name: 'NAS',
      address: 'smb://nas.local/media',
    ),
  );
  for (var i = 10; i < 40; i++) {
    files.addFolder(int.parse(source.id), 'Folder $i');
  }
  await t.pumpWidget(testApp(s, formFactor: ff, section: Section.settings));
  await settle(t);
  return (s, source);
}

Future<void> _files(
  WidgetTester t,
  ManagedSource source, {
  BuildContext? on,
}) async {
  unawaited(
    openFiles(
      on ?? t.element(find.byType(Scaffold).last),
      sourceId: int.parse(source.id),
      sourceName: source.name,
    ),
  );
  await settle(t);
  expect(_key('files-page'), findsOneWidget);
}

double _middle(WidgetTester t) =>
    t.view.physicalSize.height / t.view.devicePixelRatio / 2;

void main() {
  setUpAll(loadAppFonts);

  for (final (name, ff, size) in [
    ('desktop', FormFactor.desktop, const Size(1280, 900)),
    ('tablet', FormFactor.desktop, const Size(820, 1180)),
    ('phone', FormFactor.phone, const Size(390, 844)),
  ]) {
    testWidgets('«Файлы» with the card: every button is free, $name', (
      t,
    ) async {
      final (s, source) = await _app(t, ff, size);
      await _files(t, source);
      s.notices.post(_notice);
      await settle(t);
      expect(_card, findsOneWidget);
      if (ff == FormFactor.phone) {
        // DSN-054: a capsule in the hand opens with a tap, then it has its
        // buttons; the page keeps room for all of it.
        await t.tap(_card);
        await settle(t);
      }
      await capture(t, 'files-with-the-card-$name');
      for (final k in [
        'files-back',
        'files-new-folder',
        'files-open-trash',
        'files-upload',
        'files-menu-Folder 10',
        'files-menu-Folder 11',
      ]) {
        expect(_key(k).hitTestable(), findsOneWidget, reason: k);
      }
      expect(_key('notice-dismiss').hitTestable(), findsOneWidget);

      final list = t
          .state<ScrollableState>(
            find
                .ancestor(
                  of: _key('files-list'),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      list.jumpTo(list.maxScrollExtent);
      await settle(t);
      list.jumpTo(list.maxScrollExtent);
      await settle(t);
      final last = t.getRect(_key('files-menu-Folder 39'));
      expect(last.overlaps(t.getRect(_card)), isFalse);
      expect(_key('files-menu-Folder 39').hitTestable(), findsOneWidget);

      // It opens the menu of its row, not the film.
      list.jumpTo(0);
      await settle(t);
      await t.tap(_key('files-menu-Folder 10'));
      await settle(t);
      expect(_key('files-action-rename'), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(t);
      expect(t.getCenter(_card).dy, greaterThan(_middle(t)));

      // The page has its room back, and other pages the card at the top.
      final upload = t.getRect(_key('files-upload'));
      await t.tap(_key('files-back'));
      await settle(t);
      expect(t.getCenter(_card).dy, lessThan(_middle(t)));
      s.notices.dismiss();
      await settle(t);
      await _files(t, source);
      expect(
        t.getRect(_key('files-upload')).top,
        greaterThanOrEqualTo(upload.top),
      );
    });
  }

  for (final (name, ff, size) in [
    ('desktop', FormFactor.desktop, const Size(1280, 900)),
    ('tablet', FormFactor.desktop, const Size(820, 1180)),
    ('phone', FormFactor.phone, const Size(390, 844)),
  ]) {
    testWidgets('with the mini player too, $name', (t) async {
      final (s, source) = await _app(t, ff, size);
      final tracks = await libraryMusic(s.library).musicTracks().first;
      await s.music.play([musicRequest(tracks.first)]);
      await settle(t);
      final shell = t.state<AppShellState>(find.byType(AppShell));
      await _files(t, source, on: shell.navigatorOf(Section.settings)!.context);
      s.notices.post(_notice);
      await settle(t);
      await capture(t, 'files-with-the-card-and-music-$name');
      final card = t.getRect(_card);
      final bar = t.getRect(_key('now-playing-bar'));
      final upload = t.getRect(_key('files-upload'));
      expect(card.overlaps(bar), isFalse);
      // BUG-402: the room of the mini player is counted once.
      expect(bar.top - card.bottom, inInclusiveRange(8, 40));
      expect(upload.overlaps(card), isFalse);
      expect(upload.overlaps(bar), isFalse);
      expect(_key('files-upload').hitTestable(), findsOneWidget);

      final list = t
          .state<ScrollableState>(
            find
                .ancestor(
                  of: _key('files-list'),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      list.jumpTo(list.maxScrollExtent);
      await settle(t);
      list.jumpTo(list.maxScrollExtent);
      await settle(t);
      expect(_key('files-menu-Folder 39').hitTestable(), findsOneWidget);
      list.jumpTo(0);
      await settle(t);

      // The music stops: the card comes down.
      s.music.pause();
      await s.music.stop();
      await settle(t);
      expect(_key('now-playing-bar'), findsNothing);
      expect(t.getRect(_card).top, greaterThan(card.top));
      expect(_key('files-upload').hitTestable(), findsOneWidget);
    });
  }

  testWidgets('the file browser: the same', (t) async {
    final (s, source) = await _app(t, FormFactor.phone, const Size(390, 844));
    unawaited(openFileBrowser(t.element(find.byType(Scaffold).last), source));
    await settle(t);
    s.notices.post(_notice);
    await settle(t);
    expect(find.byType(FileBrowserScreen), findsOneWidget);
    expect(_key('browser-sort').hitTestable(), findsOneWidget);
    expect(t.getCenter(_card).dy, greaterThan(_middle(t)));
  });

  testWidgets('phone: at the bottom a swipe down closes it', (t) async {
    final (s, source) = await _app(t, FormFactor.phone, const Size(390, 844));
    await _files(t, source);
    s.notices.post(_notice);
    await settle(t);
    await t.drag(_card, const Offset(0, -80));
    await settle(t);
    expect(_card, findsOneWidget);
    await t.drag(_card, const Offset(0, 80));
    await settle(t);
    expect(_card, findsNothing);
  });

  testWidgets('another section: at the top', (t) async {
    final (s, source) = await _app(
      t,
      FormFactor.desktop,
      const Size(1280, 900),
    );
    final shell = t.state<AppShellState>(find.byType(AppShell));
    await _files(t, source, on: shell.navigatorOf(Section.settings)!.context);
    s.notices.post(_notice);
    await settle(t);
    expect(t.getCenter(_card).dy, greaterThan(_middle(t)));
    shell.select(Section.movies);
    await settle(t);
    expect(t.getCenter(_card).dy, lessThan(_middle(t)));
  });

  testWidgets('a TV keeps it at the top', (t) async {
    final (s, source) = await _app(t, FormFactor.tv, const Size(960, 540));
    await _files(t, source);
    s.notices.post(_notice);
    await settle(t);
    // Under the bar of the sections (docs/design/tv-mode.md 10.12).
    expect(
      t.getRect(find.byKey(const ValueKey('tv-message'))).top,
      closeTo(78, 1),
    );
  });
}
