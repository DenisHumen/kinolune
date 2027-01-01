// SPDX-License-Identifier: MPL-2.0
//
// UI-035: the file view «как в Nextcloud» — upload (several files, queue,
// progress, resume after a restart), new folder, rename, «Переместить в…»
// and drag and drop on desktop, copy, the trash with «Отменить», restore
// and «Очистить», the name conflict dialog («Оставить оба» by default),
// uploads into «Личное» landing in the open personal library, the
// personal storage chosen by itself and in Settings, the trash purge
// throttle and the share intake. With KINOLUNE_SCREENSHOTS_DIR set the
// frames are written (in Russian):
//   KINOLUNE_SCREENSHOTS_DIR=$PWD/../../../docs/screenshots/progress/ui-035 \
//     flutter test test/files_test.dart

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Directory;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_personal_media.dart';
import 'package:kinolune/fakes/fake_source_files.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/files/files_controller.dart';
import 'package:kinolune/files/files_screen.dart';
import 'package:kinolune/files/share_intake.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:kinolune/widgets/thing_row.dart';
import 'package:kinolune/widgets/undo_snack.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_library/pa_library.dart'
    show FilesError, NameConflict, PersonalLock;

import 'support/test_app.dart';

final ru = lookupAppLocalizations(const Locale('ru'));

Finder _key(String k) => find.byKey(ValueKey(k));

Future<void> _tapKey(WidgetTester t, String key, [int frames = 6]) async {
  final f = _key(key);
  await t.ensureVisible(f);
  await t.pump();
  await t.tap(f);
  await settle(t, frames);
}

/// Sources get numeric ids, as the core's.
class _Manager extends FakeSourceManager {
  _Manager(super.library) : super(numericIds: true);
}

/// Every source of it holds [files] files.
class _Holding extends FakeLibrary implements LibraryHoldings {
  _Holding() : super(scanStepDelay: Duration.zero);

  int files = 0;

  @override
  Future<Map<String, SourceContents>> sourceHoldings() async => {
    for (final s in await sources())
      s.id: (files: files, titles: const <String>{}),
  };
}

class _Env {
  _Env(this.s, this.files, this.personal);
  final AppServices s;
  final FakeSourceFiles files;
  final FakePersonalMedia personal;
  late int nas;
}

Future<_Env> _open(
  WidgetTester t, {
  Size size = const Size(1280, 900),
  FormFactor formFactor = FormFactor.desktop,
  Section section = Section.settings,
  Set<int> readOnly = const {},
  Preferences? preferences,
}) async {
  setSurface(t, size);
  final personal = FakePersonalMedia.demo();
  final files = FakeSourceFiles(
    readOnly: readOnly,
    now: () => DateTime(2026, 11, 17, 12),
    sizeOf: (p) => 48 * 1000 * 1000,
  );
  // As the core's refresh: files in a personal folder join its library.
  files.onRefresh = (source, touched) {
    for (final d in touched) {
      unawaited(
        files.list(source, d.dir).then((entries) {
          for (final e in entries) {
            if (!e.isFolder) {
              personal.addFile(source, e.relPath, sizeBytes: e.sizeBytes);
            }
          }
        }),
      );
    }
  };
  final s = await demoServices(
    advancedSettings: true,
    personal: personal,
    sourceManager: _Manager.new,
    files: files,
    preferences: preferences ?? MemoryPreferences(),
  );
  s.locale.value = const Locale('ru');
  final env = _Env(s, files, personal);
  final nas = await s.createSource(
    const SourceDraft(
      type: SourceType.smb,
      name: 'Домашний NAS',
      address: 'smb://nas.local/media',
    ),
  );
  env.nas = int.parse(nas.id);
  files
    ..addFolder(env.nas, 'Фильмы')
    ..addFolder(env.nas, 'Отпуск 2025')
    ..addFile(env.nas, 'Отпуск 2025/море.mp4', 820 * 1000 * 1000)
    ..addFile(env.nas, 'clip.mp4', 120 * 1000 * 1000)
    ..addFile(env.nas, 'Заметки.txt', 2048);
  await t.pumpWidget(testApp(s, formFactor: formFactor, section: section));
  await settle(t);
  return env;
}

Future<void> _openFiles(WidgetTester t, _Env env, {String dir = ''}) async {
  final context = t.element(find.byType(Scaffold).first);
  unawaited(
    openFiles(context, sourceId: env.nas, sourceName: 'Домашний NAS', dir: dir),
  );
  await settle(t, 8);
  expect(_key('files-page'), findsOneWidget);
}

/// Snack bars use a font the test does not load: none in the frames.
Future<void> _shot(WidgetTester t, String name) async {
  for (final m in t.stateList<ScaffoldMessengerState>(
    find.byType(ScaffoldMessenger),
  )) {
    m.removeCurrentSnackBar();
  }
  await t.pump();
  await capture(t, name);
}

Future<void> _menu(WidgetTester t, String path, String action) async {
  await _tapKey(t, 'files-menu-$path', 4);
  await _tapKey(t, 'files-action-$action', 6);
}

void main() {
  setUpAll(loadAppFonts);
  tearDown(() => pickUploads = systemPickUploads);

  group('file view', () {
    testWidgets('lists folders first and uploads several files', (t) async {
      final env = await _open(t);
      await _openFiles(t, env);
      // Folders first, then files by name.
      final folder = t.getTopLeft(_key('files-entry-Фильмы')).dy;
      final file = t.getTopLeft(_key('files-entry-clip.mp4')).dy;
      expect(folder, lessThan(file));
      await _shot(t, 'desktop-files');

      final hold = Completer<void>();
      env.files.holdUploads = hold;
      pickUploads = ({required bool media, String? title}) async => [
        const UploadRequest('/pick/IMG_0001.mp4'),
        const UploadRequest('/pick/IMG_0002.mp4'),
        const UploadRequest('/pick/IMG_0003.mp4'),
      ];
      await _tapKey(t, 'files-upload', 4);
      // The queue shows progress of the first file while it goes.
      expect(_key('files-uploads'), findsOneWidget);
      expect(
        find.descendant(
          of: _key('files-uploads'),
          matching: find.text(ru.filesUploadsLeft(3)),
        ),
        findsOneWidget,
      );
      // A capsule with the ring; the files are behind a press (DSN-054).
      expect(find.text('IMG_0002.mp4'), findsNothing);
      await _tapKey(t, 'files-uploads', 6);
      expect(find.text('IMG_0002.mp4'), findsOneWidget);
      await _shot(t, 'desktop-uploading');
      hold.complete();
      env.files.holdUploads = null;
      await settle(t, 12);
      expect(env.files.uploads.map((u) => u.$4), [
        'IMG_0001.mp4',
        'IMG_0002.mp4',
        'IMG_0003.mp4',
      ]);
      expect(find.text(ru.filesUploadsDone), findsOneWidget);
      expect(_key('files-entry-IMG_0002.mp4'), findsOneWidget);
      // Only the folder that changed is refreshed.
      expect(env.files.refreshes.last.$2.single.dir, '');
      await _tapKey(t, 'files-uploads-clear');
      expect(_key('files-uploads'), findsNothing);
    });

    testWidgets('the capsule of finished uploads leaves (BUG-454)', (t) async {
      final env = await _open(t);
      await _openFiles(t, env);
      pickUploads = ({required bool media, String? title}) async => [
        const UploadRequest('/pick/IMG_0001.mp4'),
      ];
      await _tapKey(t, 'files-upload', 8);
      expect(find.text(ru.filesUploadsDone), findsOneWidget);
      await t.pump(const Duration(seconds: 5));
      await settle(t, 8);
      expect(_key('files-uploads'), findsNothing);
      expect(_key('files-entry-IMG_0001.mp4'), findsOneWidget);
    });

    testWidgets('a failed upload says why and retries', (t) async {
      final env = await _open(t);
      await _openFiles(t, env);
      env.files.failNextUpload = FilesError.unavailable;
      pickUploads = ({required bool media, String? title}) async => [
        const UploadRequest('/pick/a.mp4'),
      ];
      await _tapKey(t, 'files-upload', 10);
      expect(find.text(ru.filesErrUnavailable), findsOneWidget);
      await _tapKey(t, 'files-upload-retry-a.mp4', 10);
      expect(env.files.exists(env.nas, 'a.mp4'), isTrue);
    });

    testWidgets('clearing takes a failed upload too (BUG-454)', (t) async {
      final env = await _open(t);
      await _openFiles(t, env);
      env.files.failNextUpload = FilesError.unavailable;
      pickUploads = ({required bool media, String? title}) async => [
        const UploadRequest('/pick/a.mp4'),
        const UploadRequest('/pick/b.mp4'),
      ];
      await _tapKey(t, 'files-upload', 10);
      expect(_key('files-upload-a.mp4'), findsOneWidget);
      expect(_key('files-upload-b.mp4'), findsOneWidget);
      // First what is done, then what is left of the failures.
      await _tapKey(t, 'files-uploads-clear', 6);
      expect(_key('files-upload-a.mp4'), findsOneWidget);
      expect(_key('files-upload-b.mp4'), findsNothing);
      await _tapKey(t, 'files-uploads-clear', 6);
      expect(_key('files-uploads'), findsNothing);
      expect(env.files.exists(env.nas, 'a.mp4'), isFalse);
    });

    testWidgets('a phone picks from the gallery or from files', (t) async {
      final env = await _open(
        t,
        size: const Size(400, 860),
        formFactor: FormFactor.phone,
      );
      await _openFiles(t, env);
      bool? asked;
      pickUploads = ({required bool media, String? title}) async {
        asked = media;
        return [const UploadRequest('/pick/v.mp4', ownedCopy: true)];
      };
      await _tapKey(t, 'files-upload', 4);
      expect(_key('files-upload-gallery'), findsOneWidget);
      expect(_key('files-upload-files'), findsOneWidget);
      await _shot(t, 'phone-upload-sheet');
      await _tapKey(t, 'files-upload-gallery', 12);
      expect(asked, isTrue);
      expect(env.files.exists(env.nas, 'v.mp4'), isTrue);
      await _shot(t, 'phone-files');
    });

    testWidgets('creates, opens and renames a folder', (t) async {
      final env = await _open(t);
      await _openFiles(t, env);
      await _tapKey(t, 'files-new-folder', 4);
      await t.enterText(_key('files-name'), 'Дача');
      await _tapKey(t, 'files-name-ok', 8);
      expect(env.files.exists(env.nas, 'Дача'), isTrue);
      expect(_key('files-entry-Дача'), findsOneWidget);

      await _tapKey(t, 'files-entry-Дача', 6);
      expect(_key('files-empty'), findsOneWidget);
      expect(_key('files-crumb-'), findsOneWidget);
      await _tapKey(t, 'files-crumb-', 6);
      expect(_key('files-entry-Дача'), findsOneWidget);

      await _menu(t, 'Дача', 'rename');
      await t.enterText(_key('files-name'), 'Дача 2025');
      await _tapKey(t, 'files-name-ok', 8);
      expect(env.files.exists(env.nas, 'Дача 2025'), isTrue);
      expect(env.files.exists(env.nas, 'Дача'), isFalse);
    });

    testWidgets('moves with «Переместить в…» and copies', (t) async {
      final env = await _open(t);
      await _openFiles(t, env);
      await _menu(t, 'clip.mp4', 'move');
      expect(_key('files-picker'), findsOneWidget);
      // The folder being moved is never offered; here a file moves.
      await _tapKey(t, 'files-pick-Отпуск 2025', 6);
      await _shot(t, 'desktop-move-to');
      await _tapKey(t, 'files-pick-here', 10);
      expect(env.files.exists(env.nas, 'Отпуск 2025/clip.mp4'), isTrue);
      expect(env.files.exists(env.nas, 'clip.mp4'), isFalse);
      expect(_key('files-entry-clip.mp4'), findsNothing);

      await _menu(t, 'Заметки.txt', 'copy');
      await _tapKey(t, 'files-pick-Фильмы', 6);
      await _tapKey(t, 'files-pick-here', 10);
      expect(find.text('«Заметки.txt» теперь в «Фильмы»'), findsOneWidget);
      expect(env.files.exists(env.nas, 'Фильмы/Заметки.txt'), isTrue);
      expect(env.files.exists(env.nas, 'Заметки.txt'), isTrue);

      // BUG-454: into its own folder it is a second copy, without a question.
      await _menu(t, 'Заметки.txt', 'copy');
      await _tapKey(t, 'files-pick-here', 10);
      expect(_key('files-conflict'), findsNothing);
      expect(env.files.exists(env.nas, 'Заметки.txt'), isTrue);
      expect(env.files.exists(env.nas, 'Заметки (2).txt'), isTrue);
    });

    for (final tv in [false, true]) {
      testWidgets('BUG-257: Back stops a move, not only its window, tv: $tv', (
        t,
      ) async {
        final env = await _open(
          t,
          formFactor: tv ? FormFactor.tv : FormFactor.desktop,
        );
        await _openFiles(t, env);
        final hold = env.files.holdTransfers = Completer<void>();
        await _menu(t, 'clip.mp4', 'move');
        await _tapKey(t, 'files-pick-Фильмы', 6);
        await _tapKey(t, 'files-pick-here', 10);
        expect(_key('files-transfer'), findsOneWidget);
        await t.binding.handlePopRoute();
        await settle(t, 4);
        if (tv) await t.sendKeyEvent(LogicalKeyboardKey.gameButtonB);
        await settle(t, 4);
        expect(_key('files-transfer'), findsOneWidget, reason: 'it still goes');
        // BUG-454: the press is seen while the work still stops.
        expect(
          t
              .widget<KButton>(
                find.descendant(
                  of: _key('files-transfer'),
                  matching: find.byType(KButton),
                ),
              )
              .onPressed,
          isNull,
        );
        hold.complete();
        await settle(t, 10);
        expect(_key('files-transfer'), findsNothing);
        expect(_key('files-page'), findsOneWidget);
        expect(env.files.transfers, isEmpty);
        expect(env.files.exists(env.nas, 'clip.mp4'), isTrue);
      });
    }

    testWidgets('BUG-461: Back of the system goes a folder up', (t) async {
      final env = await _open(t, formFactor: FormFactor.phone);
      await _openFiles(t, env);
      await _tapKey(t, 'files-entry-Фильмы', 8);
      expect(_key('files-crumbs'), findsOneWidget);
      await t.binding.handlePopRoute();
      await settle(t, 8);
      expect(_key('files-page'), findsOneWidget);
      expect(_key('files-crumbs'), findsNothing);
      await t.binding.handlePopRoute();
      await settle(t, 8);
      expect(_key('files-page'), findsNothing);
    });

    testWidgets('drag and drop onto a folder moves on desktop', (t) async {
      final env = await _open(t);
      await _openFiles(t, env);
      final from = t.getCenter(_key('files-entry-clip.mp4'));
      final to = t.getCenter(_key('files-entry-Фильмы'));
      final g = await t.startGesture(from);
      await t.pump(const Duration(milliseconds: 50));
      await g.moveTo(from + const Offset(0, 20));
      await t.pump();
      await g.moveTo(to);
      await t.pump();
      await g.up();
      await settle(t, 10);
      expect(env.files.exists(env.nas, 'Фильмы/clip.mp4'), isTrue);
      expect(env.files.transfers.single.$1, isTrue);
    });

    testWidgets('deletes to the trash, undoes, restores and empties', (
      t,
    ) async {
      final env = await _open(t);
      await _openFiles(t, env);
      await _menu(t, 'clip.mp4', 'trash');
      expect(env.files.exists(env.nas, 'clip.mp4'), isFalse);
      expect(find.text(ru.filesMovedToTrash('clip.mp4')), findsOneWidget);
      await _tapKey(t, 'files-undo', 8);
      expect(env.files.exists(env.nas, 'clip.mp4'), isTrue);

      await _menu(t, 'clip.mp4', 'trash');
      await _menu(t, 'Отпуск 2025', 'trash');
      await _tapKey(t, 'files-open-trash', 8);
      expect(_key('files-trash-list'), findsOneWidget);
      expect(find.text(ru.filesTrashHint), findsOneWidget);
      expect(find.text('clip.mp4'), findsOneWidget);
      expect(find.text('Отпуск 2025'), findsOneWidget);
      await _shot(t, 'desktop-trash');
      final items = await env.files.trashList(env.nas);
      final holiday = items.firstWhere((i) => i.name == 'Отпуск 2025');
      await _tapKey(t, 'files-restore-${holiday.id}', 8);
      expect(env.files.exists(env.nas, 'Отпуск 2025/море.mp4'), isTrue);

      await _tapKey(t, 'files-empty-trash', 4);
      expect(find.text(ru.filesEmptyTrashConfirm(1)), findsOneWidget);
      await _tapKey(t, 'files-confirm-ok', 8);
      expect(await env.files.trashList(env.nas), isEmpty);
      expect(_key('files-trash-empty'), findsOneWidget);
    });

    testWidgets('«Отменить» goes away by itself (BUG-178)', (t) async {
      final env = await _open(t);
      await _openFiles(t, env);
      await _menu(t, 'clip.mp4', 'trash');
      final snack = find.text(ru.filesMovedToTrash('clip.mp4'));
      expect(snack, findsOneWidget);
      await t.pump(kUndoSnackDuration);
      await settle(t, 8);
      expect(snack, findsNothing);
    });

    testWidgets('a source that was away is asked again (BUG-175)', (t) async {
      final env = await _open(t);
      final control = env.s.filesControl!;
      env.files.unreachable.add(env.nas);
      expect(await control.writable(env.nas, fresh: true), isFalse);
      env.files.unreachable.clear();
      expect(await control.writable(env.nas), isTrue);
    });

    testWidgets('a read-only source has no «Файлы» in the browser', (t) async {
      final env = await _open(t, readOnly: {101});
      final ro = await env.s.createSource(
        const SourceDraft(
          type: SourceType.webdav,
          name: 'Только чтение',
          address: 'https://dav.local/',
        ),
      );
      expect(ro.id, '101');
      expect(await env.s.filesControl!.writable(101), isFalse);
      expect(await env.s.filesControl!.writable(env.nas), isTrue);
    });
  });

  group('name conflict', () {
    Future<void> uploadClip(WidgetTester t) async {
      pickUploads = ({required bool media, String? title}) async => [
        const UploadRequest('/pick/clip.mp4'),
      ];
      await _tapKey(t, 'files-upload', 6);
    }

    testWidgets('«Оставить оба» is the default', (t) async {
      final env = await _open(t);
      await _openFiles(t, env);
      await uploadClip(t);
      expect(_key('files-conflict'), findsOneWidget);
      expect(find.text(ru.filesConflictOne('clip.mp4')), findsOneWidget);
      final keep = t.widget<ThingRow>(_key('files-conflict-keep'));
      expect(keep.autofocus, isTrue);
      await _shot(t, 'desktop-conflict');
      await _tapKey(t, 'files-conflict-keep', 12);
      expect(env.files.exists(env.nas, 'clip (2).mp4'), isTrue);
      expect(env.files.sizeAt(env.nas, 'clip.mp4'), 120 * 1000 * 1000);
    });

    testWidgets('«Заменить» sends the old one to the trash', (t) async {
      final env = await _open(t);
      await _openFiles(t, env);
      await uploadClip(t);
      await _tapKey(t, 'files-conflict-replace', 12);
      expect(env.files.sizeAt(env.nas, 'clip.mp4'), 48 * 1000 * 1000);
      expect((await env.files.trashList(env.nas)).single.original, 'clip.mp4');
    });

    testWidgets('«Пропустить» writes nothing', (t) async {
      final env = await _open(t);
      await _openFiles(t, env);
      await uploadClip(t);
      await _tapKey(t, 'files-conflict-skip', 12);
      expect(env.files.uploads, isEmpty);
      expect(env.files.sizeAt(env.nas, 'clip.mp4'), 120 * 1000 * 1000);
    });

    testWidgets('a taken folder name keeps both', (t) async {
      final env = await _open(t);
      await _openFiles(t, env);
      await _tapKey(t, 'files-new-folder', 4);
      await t.enterText(_key('files-name'), 'Фильмы');
      await _tapKey(t, 'files-name-ok', 6);
      // A folder is never replaced.
      expect(_key('files-conflict-replace'), findsNothing);
      await _tapKey(t, 'files-conflict-keep', 8);
      expect(env.files.exists(env.nas, 'Фильмы (2)'), isTrue);
    });
  });

  group('«Личное»', () {
    testWidgets('uploads land in the open library unrecognized', (t) async {
      final env = await _open(
        t,
        size: const Size(400, 860),
        formFactor: FormFactor.phone,
        section: Section.personal,
      );
      // «Домашнее видео» (id 2) has no lock.
      await _tapKey(t, 'personal-library-2', 8);
      expect(_key('personal-library-page-2'), findsOneWidget);
      pickUploads = ({required bool media, String? title}) async => [
        const UploadRequest('/cache/VID_1.mp4', ownedCopy: true),
        const UploadRequest('/cache/VID_2.mp4', ownedCopy: true),
        const UploadRequest('/cache/VID_3.mp4', ownedCopy: true),
      ];
      await _tapKey(t, 'personal-upload', 4);
      // BUG-224: the white button would shine through the sheet's glass.
      expect(_key('personal-upload'), findsNothing);
      await _tapKey(t, 'personal-upload-gallery', 20);
      expect(_key('personal-upload'), findsOneWidget);
      // The first writable source holds Kinolune/<library>, now a folder
      // of the library.
      const dir = 'Kinolune/Домашнее видео';
      for (final n in ['VID_1.mp4', 'VID_2.mp4', 'VID_3.mp4']) {
        expect(env.files.exists(env.nas, '$dir/$n'), isTrue, reason: n);
      }
      final lib = (await env.personal.libraries()).firstWhere((l) => l.id == 2);
      expect(
        lib.folders.map((f) => (f.sourceId, f.path)),
        contains((env.nas, '/$dir')),
      );
      final titles = (await env.personal.videos(2)).map((v) => v.title);
      expect(titles, containsAll(['VID_1', 'VID_2', 'VID_3']));
      await settle(t, 6);
      expect(find.text('VID_2'), findsOneWidget);
      await _shot(t, 'phone-personal-uploaded');

      // «Файлы» opens that folder; its root is the library.
      await _tapKey(t, 'personal-menu', 6);
      await _tapKey(t, 'personal-files', 8);
      expect(_key('files-page'), findsOneWidget);
      expect(_key('files-entry-$dir/VID_1.mp4'), findsOneWidget);
      expect(find.text('Домашнее видео'), findsWidgets);
      await _shot(t, 'phone-personal-files');
    });

    // BUG-267.
    testWidgets('the files of a library close when it locks, not while a '
        'file is being picked', (t) async {
      final env = await _open(t, section: Section.personal);
      await env.personal.unlock(1, '2468');
      await _tapKey(t, 'personal-library-1', 8);
      await _tapKey(t, 'personal-menu', 6);
      await _tapKey(t, 'personal-files', 8);
      expect(_key('files-page'), findsOneWidget);

      // Android's picker is another app: the library locks meanwhile.
      pickUploads = ({required bool media, String? title}) async {
        await env.personal.lockAll();
        await Future<void>.delayed(const Duration(milliseconds: 300));
        return [const UploadRequest('/cache/VID_1.mp4', ownedCopy: true)];
      };
      await _tapKey(t, 'files-upload', 20);
      expect(env.files.exists(env.nas, 'Kinolune/Семья/VID_1.mp4'), isTrue);
      expect(_key('files-page'), findsNothing);

      // A dialog that names a file goes too.
      await env.personal.unlock(1, '2468');
      await settle(t, 4);
      await _tapKey(t, 'personal-library-1', 8);
      await _tapKey(t, 'personal-menu', 6);
      await _tapKey(t, 'personal-files', 8);
      await _menu(t, 'Kinolune/Семья/VID_1.mp4', 'rename');
      expect(_key('files-name'), findsOneWidget);
      await env.personal.lockAll();
      await settle(t, 8);
      expect(_key('files-name'), findsNothing);
      expect(_key('files-page'), findsNothing);
    });

    testWidgets('the first upload makes «Личное» when there is none', (
      t,
    ) async {
      final env = await _open(t);
      for (final l in await env.personal.libraries()) {
        if (l.locked) await env.personal.unlock(l.id, '2468');
        await env.personal.deleteLibrary(l.id);
      }
      final c = env.s.filesControl!;
      final lib = await c.defaultLibrary(ru.filesPersonalName);
      expect(lib?.name, 'Личное');
      final target = await c.uploadFolderOf(lib!);
      expect(target, (env.nas, 'Kinolune/Личное'));
    });
  });

  group('personal storage', () {
    FilesController controller({
      required FakeSourceFiles files,
      required List<ManagedSource> sources,
      Preferences? prefs,
      Future<int> Function()? device,
    }) => FilesController(
      files: files,
      preferences: prefs ?? MemoryPreferences(),
      sources: () => sources,
      createDeviceSource: device,
      fileSize: (_) async => 1000,
      deleteLocal: (_) async {},
    );

    ManagedSource src(int id, SourceType type) =>
        ManagedSource(id: '$id', type: type, name: 'S$id', address: 'x');

    test('the first writable source, else the device folder', () async {
      final files = FakeSourceFiles(readOnly: {1});
      final sources = [
        src(1, SourceType.smb),
        src(2, SourceType.jellyfin),
        src(3, SourceType.webdav),
      ];
      var c = controller(files: files, sources: sources);
      expect(await c.storagePlace(), const StoragePlace(3, 'Kinolune'));

      var made = 0;
      final none = FakeSourceFiles(readOnly: {1, 3});
      final withDevice = [...sources];
      c = controller(
        files: none,
        sources: withDevice,
        device: () async {
          made++;
          withDevice.add(src(9, SourceType.local));
          return 9;
        },
      );
      expect(await c.storagePlace(), const StoragePlace(9, '', onDevice: true));
      expect(made, 1);
    });

    test('Settings can pin a source or this device', () async {
      final files = FakeSourceFiles();
      final sources = [src(1, SourceType.smb), src(2, SourceType.sftp)];
      final prefs = MemoryPreferences();
      final c = controller(
        files: files,
        sources: sources,
        prefs: prefs,
        device: () async => 7,
      );
      await c.setStorageChoice(const SourceStorage(2));
      expect(await c.storagePlace(), const StoragePlace(2, 'Kinolune'));
      expect(await prefs.read(FilesPrefs.storage), 'source:2');
      await c.setStorageChoice(const DeviceStorage());
      expect(await c.storagePlace(), const StoragePlace(7, '', onDevice: true));
      await c.setStorageChoice(const AutoStorage());
      expect(await prefs.read(FilesPrefs.storage), isNull);
      expect(await c.storagePlace(), const StoragePlace(1, 'Kinolune'));
    });

    test('the queue survives a restart and resumes', () async {
      final prefs = MemoryPreferences();
      final files = FakeSourceFiles()..holdUploads = Completer<void>();
      final sources = [src(1, SourceType.smb)];
      final first = controller(files: files, sources: sources, prefs: prefs);
      await first.enqueue(
        const [UploadRequest('/a.mp4'), UploadRequest('/b.mp4')],
        sourceId: 1,
        dir: 'In',
        conflict: NameConflict.keepBoth,
      );
      await pumpEventQueue();
      final saved = jsonDecode((await prefs.read(FilesPrefs.queue))!) as List;
      expect(saved, hasLength(2));
      expect((saved.first as Map)['started'], isTrue);

      // The app is gone; a new one starts with the same preferences.
      final again = FakeSourceFiles();
      final second = controller(files: again, sources: sources, prefs: prefs);
      await second.start();
      for (var i = 0; i < 20 && second.pendingUploads > 0; i++) {
        await pumpEventQueue();
      }
      expect(again.exists(1, 'In/a.mp4'), isTrue);
      expect(again.exists(1, 'In/b.mp4'), isTrue);
      expect(await prefs.read(FilesPrefs.queue), isNull);
    });

    test('a file finished before the restart is not uploaded twice', () async {
      final prefs = MemoryPreferences();
      await prefs.write(
        FilesPrefs.queue,
        jsonEncode([
          {
            'id': 'up-1',
            'path': '/a.mp4',
            'source': 1,
            'dir': '',
            'name': 'a.mp4',
            'size': 1000,
            'started': true,
          },
        ]),
      );
      final files = FakeSourceFiles()..addFile(1, 'a.mp4', 1000);
      final c = controller(
        files: files,
        sources: [src(1, SourceType.smb)],
        prefs: prefs,
      );
      await c.start();
      for (var i = 0; i < 20 && c.pendingUploads > 0; i++) {
        await pumpEventQueue();
      }
      expect(files.uploads, isEmpty);
      expect(files.exists(1, 'a (2).mp4'), isFalse);
      expect(c.uploads.single.state, UploadState.done);
    });

    test('the trash is purged once a day per writable source', () async {
      var now = DateTime(2026, 11, 17, 9);
      final prefs = MemoryPreferences();
      final files = FakeSourceFiles(readOnly: {2});
      final c = FilesController(
        files: files,
        preferences: prefs,
        sources: () => [
          src(1, SourceType.smb),
          src(2, SourceType.webdav),
          src(3, SourceType.jellyfin),
        ],
        clock: () => now,
      );
      await c.purgeTrashes();
      expect(files.purges, [1, 2]);
      now = now.add(const Duration(hours: 5));
      await c.purgeTrashes();
      expect(files.purges, [1, 2]);
      now = now.add(const Duration(days: 1));
      await c.purgeTrashes();
      expect(files.purges, [1, 2, 1, 2]);
    });
  });

  group('settings', () {
    testWidgets('«Личное хранилище» shows and changes the place', (t) async {
      final env = await _open(t, size: const Size(1280, 1600));
      final tile = _key('settings-personal-storage');
      await t.ensureVisible(tile);
      await settle(t, 6);
      expect(find.text(ru.filesStorageNow('Домашний NAS')), findsOneWidget);
      await _shot(t, 'desktop-settings-storage');
      await _tapKey(t, 'settings-personal-storage', 8);
      expect(_key('files-storage-dialog'), findsOneWidget);
      expect(_key('files-storage-source:${env.nas}'), findsOneWidget);
      await _tapKey(t, 'files-storage-source:${env.nas}', 8);
      expect(
        await env.s.preferences.read(FilesPrefs.storage),
        'source:${env.nas}',
      );
    });
  });

  test('a share hands its files over once Dart listens', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('test/share');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'take') return ['/cache/shared/1/a.mp4'];
          return null;
        });
    final got = <List<String>>[];
    final intake = ShareIntake(
      channel: channel,
      onShared: (p) async => got.add(p),
    );
    await intake.start();
    expect(got.single, ['/cache/shared/1/a.mp4']);
    intake.dispose();
  });

  test('BUG-463: files that could not be taken are not passed over', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('test/share-failed');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => switch (call.method) {
        'take' => <String>[],
        'takeFailed' => 2,
        _ => null,
      },
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final failed = <int>[];
    final intake = ShareIntake(
      channel: channel,
      onShared: (_) async => fail('nothing came'),
      onFailed: failed.add,
    );
    // Before the app listened, and while it runs.
    await intake.start();
    expect(failed, [2]);
    await messenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('failed', 1),
      ),
      (_) {},
    );
    expect(failed, [2, 1]);
    intake.dispose();
  });

  // BUG-271: on a profile switch the new shell listens before the old one is
  // disposed, and the old one took the channel away with it.
  test('a share after a profile switch reaches the new shell', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('test/share-switch');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final takes = <Completer<List<String>>>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'take') return null;
      takes.add(Completer());
      return takes.last.future;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final before = <List<String>>[];
    final after = <List<String>>[];
    final old = ShareIntake(
      channel: channel,
      onShared: (p) async => before.add(p),
    );
    final next = ShareIntake(
      channel: channel,
      onShared: (p) async => after.add(p),
    );
    final oldStarted = old.start();
    final nextStarted = next.start();
    old.dispose();
    // What the old one asked for comes only now: not lost either.
    takes[0].complete(['/cache/shared/1/a.mp4']);
    takes[1].complete([]);
    await Future.wait([oldStarted, nextStarted]);
    expect(after, [
      ['/cache/shared/1/a.mp4'],
    ]);

    Object? reply;
    await messenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('shared', ['/cache/shared/2/b.mp4']),
      ),
      (data) {
        if (data == null) return;
        reply = const StandardMethodCodec().decodeEnvelope(data);
      },
    );
    expect(reply, isTrue);
    expect(after.last, ['/cache/shared/2/b.mp4']);
    expect(before, isEmpty);
    next.dispose();
  });

  // BUG-096: on iOS the app's folder in «Files» (`Documents`) is the device
  // folder, and «Личное» gets its folder there at start — also when empty,
  // so «Files» shows the app's folder; elsewhere nothing is made at start.
  group('the app folder in «Files»', () {
    Future<(AppServices, FakeSourceFiles, FakePersonalMedia, Directory)> start(
      WidgetTester t, {
      required bool filesAppFolder,
      FakeLibrary? library,
    }) async {
      final docs = await t.runAsync(
        () => Directory.systemTemp.createTemp('bug096'),
      );
      addTearDown(() => t.runAsync(() => docs!.delete(recursive: true)));
      final files = FakeSourceFiles();
      final personal = FakePersonalMedia();
      final s = await t.runAsync(
        () => demoServices(
          library: library,
          personal: personal,
          sourceManager: _Manager.new,
          files: files,
          preferences: MemoryPreferences()
            ..values[Preferences.onboardingDone] = 'true',
          deviceFolder: () async => docs!.path,
          filesAppFolder: filesAppFolder,
        ),
      );
      // The set-up runs after the start, unawaited: let it finish.
      for (var i = 0; i < 20; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      return (s!, files, personal, docs!);
    }

    testWidgets('iOS: «Личное» has its folder there from the start', (t) async {
      final (s, files, personal, docs) = await start(t, filesAppFolder: true);
      final device = await s.filesControl!.deviceSourceId();
      expect(device, isNotNull);
      final source = s.managedSources.firstWhere((m) => m.id == '$device');
      expect(source.type, SourceType.local);
      expect(source.address, docs.path);
      final lib = (await personal.libraries()).single;
      final name = lib.name;
      expect(
        lib.folders.map((f) => (f.sourceId, f.path)),
        contains((device, '/$name')),
      );
      expect(files.exists(device!, name), isTrue);

      // The same at the next start; a folder removed in «Files» comes back.
      files.deletePermanently(device, name);
      expect(files.exists(device, name), isFalse);
      await t.runAsync(s.linkFilesAppFolder);
      expect(files.exists(device, name), isTrue);
      expect((await personal.libraries()).single.folders, hasLength(1));
    });

    testWidgets('empty, it is not in the lists; a folder of the person is', (
      t,
    ) async {
      final library = _Holding();
      final (s, _, _, docs) = await start(
        t,
        filesAppFolder: true,
        library: library,
      );
      final own = '${await s.filesControl!.deviceSourceId()}';
      final films = (await t.runAsync(
        () => s.createSource(
          SourceDraft(
            type: SourceType.local,
            name: 'Films',
            address: '${docs.path}-films',
          ),
        ),
      ))!;
      expect(s.managedSources.map((m) => m.id), containsAll([own, films.id]));
      expect(s.shownManagedSources.map((m) => m.id), [films.id]);
      expect(s.shownSources.map((m) => m.id), [films.id]);

      // The first file brings it into the lists.
      library.files = 1;
      await t.runAsync(s.refreshSources);
      expect(s.shownSources.map((m) => m.id), containsAll([own, films.id]));
    });

    testWidgets('other platforms: nothing is made at start', (t) async {
      final (s, _, personal, _) = await start(t, filesAppFolder: false);
      expect(await s.filesControl!.deviceSourceId(), isNull);
      expect(await personal.libraries(), isEmpty);
    });

    // Every profile's first library is «Личное», and the core keeps a
    // folder in one library only: the second profile's «Личное» gets a
    // folder of its own, not the first profile's.
    test('two profiles with «Личное» get two folders', () async {
      final files = FakeSourceFiles();
      final personal = FakePersonalMedia();
      final first = await personal.createLibrary('Личное');
      final second = await personal.createLibrary('Личное');
      final c = FilesController(
        files: files,
        preferences: MemoryPreferences(),
        sources: () => const [],
        personal: personal,
        createDeviceSource: () async => 5,
      );
      // The source is made once; then it is found among the sources.
      expect(await c.linkDeviceFolder(first, owner: 'Аня'), (5, 'Личное'));
      final c2 = FilesController(
        files: files,
        preferences: MemoryPreferences()..values[FilesPrefs.deviceSource] = '5',
        sources: () => const [
          ManagedSource(
            id: '5',
            type: SourceType.local,
            name: 'S5',
            address: 'x',
          ),
        ],
        personal: personal,
      );
      expect(await c2.linkDeviceFolder(second, owner: 'Маша'), (
        5,
        'Личное (Маша)',
      ));
      expect(files.exists(5, 'Личное (Маша)'), isTrue);
      final libs = {for (final l in await personal.libraries()) l.id: l};
      expect(libs[first.id]!.folders.single.path, '/Личное');
      expect(libs[second.id]!.folders.single.path, '/Личное (Маша)');
      // The next start finds the folder it has.
      final again = libs[second.id]!;
      expect(await c2.linkDeviceFolder(again, owner: 'Маша'), (
        5,
        'Личное (Маша)',
      ));

      // Without a profile name (or with the same one): a number.
      final third = await personal.createLibrary('Личное');
      expect(await c2.linkDeviceFolder(third), (5, 'Личное 2'));
    });

    test('a locked library gets no folder', () async {
      final files = FakeSourceFiles();
      final personal = FakePersonalMedia();
      final lib = await personal.createLibrary('Семья');
      await personal.setLock(lib.id, PersonalLock.pin, secret: '2468');
      await personal.lockLibrary(lib.id);
      var made = 0;
      final c = FilesController(
        files: files,
        preferences: MemoryPreferences(),
        sources: () => const [],
        personal: personal,
        createDeviceSource: () async => ++made,
      );
      final locked = (await personal.libraries()).single;
      expect(locked.locked, isTrue);
      expect(await c.linkDeviceFolder(locked), isNull);
      expect(made, 0);
    });
  });

  test('BUG-646: an upload makes a folder removed on the NAS again', () async {
    final files = FakeSourceFiles()..addFolder(4, 'Kinolune/Clips');
    await files.deletePermanently(4, 'Kinolune/Clips');
    expect(files.exists(4, 'Kinolune/Clips'), isFalse);
    final c = FilesController(
      files: files,
      preferences: MemoryPreferences(),
      sources: () => const [],
    );
    await c.enqueue(
      const [UploadRequest('/p/a.mp4')],
      sourceId: 4,
      dir: 'Kinolune/Clips',
    );
    for (var i = 0; i < 200 && c.pendingUploads > 0; i++) {
      await pumpEventQueue();
    }
    expect(files.exists(4, 'Kinolune/Clips/a.mp4'), isTrue);
  });

  test('a library of the personal storage keeps its folder', () async {
    final files = FakeSourceFiles();
    final personal = FakePersonalMedia();
    final lib = await personal.createLibrary('Семья');
    final c = FilesController(
      files: files,
      preferences: MemoryPreferences(),
      sources: () => [
        const ManagedSource(
          id: '4',
          type: SourceType.local,
          name: 'L',
          address: '/l',
        ),
      ],
      personal: personal,
    );
    expect(await c.uploadFolderOf(lib), (4, 'Kinolune/Семья'));
    final again = (await personal.libraries()).single;
    expect(await c.uploadFolderOf(again), (4, 'Kinolune/Семья'));
    expect(again.folders.single.path, '/Kinolune/Семья');
  });
}
