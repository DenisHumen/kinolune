// SPDX-License-Identifier: MPL-2.0
//
// BUG-216: folders outside the app on iPhone and iPad. BUG-217: a folder is
// in the library once.
//
//     flutter test test/folder_access_test.dart
@TestOn('!windows')
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/fakes/fake_twitch_archive.dart';
import 'package:kinolune/platform/folder_access.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/sources/availability.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/twitch/twitch_archive.dart';

import 'support/test_app.dart';

SourceDraft _folder(String path, {String name = 'Films'}) =>
    SourceDraft(type: SourceType.local, name: name, address: path);

/// The archive of a full build with its folders outside the app.
class _Archive extends FakeTwitchArchive {
  _Archive({this.readable = true, this.writable = true})
    : super(
        settings: const TwitchArchiveSettings(
          downloadsDir: '/drive/VODs',
          recordingsDir: '/drive/Streams',
        ),
      );

  final bool readable;
  final bool writable;

  @override
  Future<TwitchArchiveSettings> settings() =>
      readable ? super.settings() : throw StateError('signed out');

  @override
  Future<void> setSettings(TwitchArchiveSettings settings) =>
      writable ? super.setSettings(settings) : throw StateError('busy');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/folders');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];

  void runner(Future<Object?>? Function(MethodCall call) answer) {
    calls.clear();
    messenger.setMockMethodCallHandler(channel, (call) {
      calls.add(call);
      return answer(call);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }

  group('FolderAccess', () {
    test('the runner picks and opens the folders on iOS', () async {
      runner(
        (call) async => switch (call.method) {
          'pick' => '/a/Films',
          'restore' => {'/a/Old': '/a/New'},
          _ => null,
        },
      );
      final access = FolderAccess(channel: channel, onIos: true);
      expect(await access.pick(), '/a/Films');
      expect(await access.restore(), {'/a/Old': '/a/New'});
      await access.forget('/a/Films');
      expect(calls.last.arguments, '/a/Films');
    });

    test('a folder that does not answer does not hold the start', () async {
      runner((_) => Future<Object?>.delayed(const Duration(seconds: 1)));
      final access = FolderAccess(channel: channel, onIos: true);
      expect(
        await access.restore(wait: const Duration(milliseconds: 20)),
        isEmpty,
      );
    });

    test('elsewhere the runner is not asked', () async {
      runner((_) async => null);
      final access = FolderAccess(channel: channel, onIos: false);
      expect(await access.restore(), isEmpty);
      await access.forget('/a');
      expect(calls, isEmpty);
    });
  });

  group('sources', () {
    Future<AppServices> start({
      Map<String, String> moved = const {},
      SourceManager? manager,
    }) => demoServices(
      empty: true,
      movedFolders: moved,
      sourceManager: (library) => manager ?? FakeSourceManager(library),
    );

    test('a folder of the library is not added again', () async {
      final s = await start();
      await s.createSource(_folder('/var/media'));
      for (final again in [
        '/var/media',
        '/var/media/',
        '/private/var/media',
        '/var/media/Films/2020',
      ]) {
        await expectLater(
          s.createSource(_folder(again)),
          throwsA(
            isA<SourceException>().having(
              (e) => e.code,
              'code',
              SourceErrorCode.alreadyAdded,
            ),
          ),
          reason: again,
        );
      }
      // Another folder with a longer name of the same start is another one.
      await s.createSource(_folder('/var/media2'));
      expect(s.managedSources, hasLength(2));
    });

    // BUG-234: the other order, the outer folder second.
    test('a folder that holds one of the library is not added', () async {
      final s = await start();
      await s.createSource(_folder('/srv/media/Films'));
      for (final outer in ['/srv/media', '/srv/media/']) {
        await expectLater(
          s.createSource(_folder(outer)),
          throwsA(
            isA<SourceException>()
                .having((e) => e.code, 'code', SourceErrorCode.holdsAdded)
                .having((e) => e.detail, 'detail', endsWith('Films')),
          ),
          reason: outer,
        );
      }
      // Next to it, and only for browsing: nothing is there twice.
      await s.createSource(_folder('/srv/media/Fil'));
      await s.createSource(
        const SourceDraft(
          type: SourceType.local,
          name: 'All',
          address: '/srv/media',
          scanIntoLibrary: false,
        ),
      );
      expect(s.managedSources, hasLength(3));
    });

    // BUG-234: the edit form must not make the overlap either.
    test('an edited source does not overlap one of the library', () async {
      final s = await start();
      SourceDraft all(String path, {bool scan = true, String name = 'All'}) =>
          SourceDraft(
            type: SourceType.local,
            name: name,
            address: path,
            scanIntoLibrary: scan,
          );
      Matcher refused(SourceErrorCode code) =>
          throwsA(isA<SourceException>().having((e) => e.code, 'code', code));
      final films = await s.createSource(_folder('/srv/media/Films'));
      final outer = await s.createSource(all('/srv/media', scan: false));
      // The scan is switched on.
      await expectLater(
        s.updateSource(outer.id, all('/srv/media')),
        refused(SourceErrorCode.holdsAdded),
      );
      expect(s.managedSource(outer.id)!.scanIntoLibrary, isFalse);
      // The folder is changed.
      final other = await s.createSource(all('/srv/other'));
      await expectLater(
        s.updateSource(other.id, all('/srv/media')),
        refused(SourceErrorCode.holdsAdded),
      );
      await expectLater(
        s.updateSource(other.id, all('/srv/media/Films/2020')),
        refused(SourceErrorCode.alreadyAdded),
      );
      expect(s.managedSource(other.id)!.address, '/srv/other');
      // A source is not in its own way: a new name, a folder above.
      await s.updateSource(other.id, all('/srv/other', name: 'Other'));
      await s.updateSource(films.id, _folder('/srv/media'));
      expect(s.managedSource(films.id)!.address, '/srv/media');
    });

    // BUG-234: sources that overlap since before can still be edited.
    test('an old overlap does not block other settings', () async {
      final s = await start();
      await s.createSource(_folder('/srv/media/Films'));
      final outer = await s.sourceManager.create(_folder('/srv/media'));
      await s.refreshSources();
      await s.updateSource(outer.id, _folder('/srv/media/', name: 'All'));
      expect(s.managedSource(outer.id)!.name, 'All');
    });

    test('a removed source leaves no access to its folder', () async {
      runner((_) async => null);
      FolderAccess.instance = FolderAccess(channel: channel, onIos: true);
      addTearDown(() => FolderAccess.instance = FolderAccess());
      final s = await start();
      final added = await s.createSource(_folder('/drive/My Films'));
      await s.deleteSource(added.id);
      expect(calls.single.method, 'forget');
      expect(calls.single.arguments, '/drive/My Films');
    });

    // BUG-266: the app was started without the drive.
    test('a drive connected later opens when the app comes back', () async {
      var moved = const <String, String>{};
      runner((call) async => call.method == 'restore' ? moved : null);
      FolderAccess.instance = FolderAccess(channel: channel, onIos: true);
      addTearDown(() => FolderAccess.instance = FolderAccess());
      final s = await start();
      final added = await s.createSource(_folder('/drive/Films'));
      await s.checkLibraryNow();
      expect(calls.map((c) => c.method), ['restore']);
      expect(s.managedSource(added.id)!.address, '/drive/Films');

      moved = const {'/drive/Films': '/drive 2/Films'};
      calls.clear();
      await s.checkLibraryNow();
      expect(calls.map((c) => c.method), ['restore', 'followed']);
      expect(s.managedSource(added.id)!.address, '/drive 2/Films');

      // So do a check and a scan asked for by hand.
      moved = const {};
      calls.clear();
      await s.checkSource(added.id);
      await s.scan(sourceId: added.id);
      expect(calls.map((c) => c.method), ['restore', 'restore']);
    });

    test('a folder that is back is checked and watched again', () async {
      final drive = Directory.systemTemp.createTempSync('kinolune-drive-');
      addTearDown(() {
        if (drive.existsSync()) drive.deleteSync(recursive: true);
      });
      final monitor = FakeAvailability();
      final library = FakeLibrary(scanStepDelay: Duration.zero);
      final s = await demoServices(
        library: library,
        availability: monitor,
        sourceManager: FakeSourceManager.new,
      );
      final added = await s.createSource(_folder(drive.path));
      monitor.targets = [
        TargetAvailability(
          id: 'source:${added.id}',
          kind: 'local',
          name: 'Films',
          status: Availability.unavailable,
        ),
      ];
      drive.deleteSync();
      final before = library.watchStarts;
      await s.checkLibraryNow();
      expect(monitor.retried, isEmpty);
      expect(library.watchStarts, before);

      drive.createSync();
      await s.checkLibraryNow();
      expect(monitor.retried, ['source:${added.id}']);
      expect(library.watchStarts, before + 1);
      // The new watcher is there before the check.
      expect(library.checks, hasLength(2));
    });

    test('a folder the monitor sees first is watched again too', () async {
      final drive = Directory.systemTemp.createTempSync('kinolune-drive-');
      addTearDown(() => drive.deleteSync(recursive: true));
      final monitor = FakeAvailability();
      final library = FakeLibrary(scanStepDelay: Duration.zero);
      final s = await demoServices(
        library: library,
        availability: monitor,
        sourceManager: FakeSourceManager.new,
      );
      final added = await s.createSource(_folder(drive.path));
      List<TargetAvailability> now(Availability status) => [
        TargetAvailability(
          id: 'source:${added.id}',
          kind: 'local',
          name: 'Films',
          status: status,
        ),
      ];
      monitor.targets = now(Availability.noAccess);
      runner((_) async {
        monitor.targets = now(Availability.available);
        return null;
      });
      FolderAccess.instance = FolderAccess(channel: channel, onIos: true);
      addTearDown(() => FolderAccess.instance = FolderAccess());
      final before = library.watchStarts;
      await s.checkLibraryNow();
      expect(library.watchStarts, before + 1);
    });

    test('a source follows its folder', () async {
      runner((_) async => null);
      FolderAccess.instance = FolderAccess(channel: channel, onIos: true);
      addTearDown(() => FolderAccess.instance = FolderAccess());
      final library = await start();
      final added = await library.createSource(_folder('/drive/Films'));
      final s = await demoServices(
        empty: true,
        movedFolders: {'/drive/Films': '/drive/Movies'},
        sourceManager: (_) => library.sourceManager,
      );
      final source = s.managedSources.singleWhere((m) => m.id == added.id);
      expect(source.address, '/drive/Movies');
      expect(calls.single.method, 'followed');
    });

    // BUG-262: downloads and recordings of Twitch in a renamed folder.
    group('Twitch folders', () {
      const moved = {'/drive/VODs': '/drive/Old', '/drive/Films': '/drive/New'};

      Future<AppServices> restart(_Archive archive) async {
        runner((_) async => null);
        FolderAccess.instance = FolderAccess(channel: channel, onIos: true);
        addTearDown(() => FolderAccess.instance = FolderAccess());
        final before = await start();
        await before.createSource(_folder('/drive/Films'));
        return demoServices(
          empty: true,
          movedFolders: moved,
          sourceManager: (_) => before.sourceManager,
          twitchArchive: archive,
        );
      }

      test('follow like a source', () async {
        final archive = _Archive();
        await restart(archive);
        final s = await archive.settings();
        expect(s.downloadsDir, '/drive/Old');
        expect(s.recordingsDir, '/drive/Streams');
        expect(calls.single.method, 'followed');
        expect(calls.single.arguments, moved);
      });

      test('are told again when they were not saved or read', () async {
        for (final archive in [
          _Archive(writable: false),
          _Archive(readable: false),
        ]) {
          await restart(archive);
          expect(calls.single.method, 'followed');
          expect(calls.single.arguments, {'/drive/Films': '/drive/New'});
        }
      });

      // BUG-266: no source on the drive, only the archive.
      test('follow a drive connected later', () async {
        runner(
          (call) async => call.method == 'restore'
              ? const {'/drive/VODs': '/drive 2/VODs'}
              : null,
        );
        FolderAccess.instance = FolderAccess(channel: channel, onIos: true);
        addTearDown(() => FolderAccess.instance = FolderAccess());
        for (final (archive, folder, told) in [
          (_Archive(), '/drive 2/VODs', ['restore', 'followed']),
          (_Archive(writable: false), '/drive/VODs', ['restore']),
        ]) {
          calls.clear();
          final library = FakeLibrary(scanStepDelay: Duration.zero);
          final s = await demoServices(
            library: library,
            twitchArchive: archive,
          );
          final before = library.watchStarts;
          await s.checkLibraryNow();
          expect((await archive.settings()).downloadsDir, folder);
          expect(calls.map((c) => c.method), told);
          expect(library.watchStarts, before, reason: 'no source moved');
        }
      });

      test('stay open when a source with the same folder goes', () async {
        runner((_) async => null);
        FolderAccess.instance = FolderAccess(channel: channel, onIos: true);
        addTearDown(() => FolderAccess.instance = FolderAccess());
        final s = await demoServices(empty: true, twitchArchive: _Archive());
        final added = await s.createSource(_folder('/drive/VODs'));
        await s.deleteSource(added.id);
        expect(calls, isEmpty);
      });
    });
  });
}
