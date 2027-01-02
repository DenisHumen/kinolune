// SPDX-License-Identifier: MPL-2.0
//
// NET-018 in the app: DLNA servers found on the network (SSDP) next to the
// mDNS shares, the DLNA and M3U playlist forms without a login, and the
// address rules of both kinds.

import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:file_picker_linux/file_picker_linux.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/picked_playlist.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/core_discovery.dart';
import 'package:kinolune/sources/discovery.dart';
import 'package:kinolune/sources/source_address.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_core/pa_core.dart';
import 'package:path/path.dart' as p;

import 'support/test_app.dart';

final en = lookupAppLocalizations(const Locale('en'));

const _nas = DiscoveredSource(
  type: SourceType.dlna,
  name: 'Living-room NAS',
  host: '192.168.1.20',
  url: 'http://192.168.1.20:8200/rootDesc.xml',
  secure: false,
);

/// The window of the system: the file at [path] is chosen in it.
class _Window extends FilePickerPlatform {
  _Window(this.path);

  final String path;

  @override
  Future<List<PlatformFile>> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async => [LinuxPlatformFile.fromPath(path)];
}

class _FakeCore implements DiscoveryCore {
  final _lists = StreamController<List<CoreDiscoveredService>>.broadcast();

  void emit(List<CoreDiscoveredService> list) => _lists.add(list);

  @override
  Stream<List<CoreDiscoveredService>> watch() => _lists.stream;

  @override
  Future<void> browse(List<CoreServiceKind> kinds) async {}

  @override
  Future<void> stop(List<CoreServiceKind> kinds) async {}

  @override
  Future<void> close() async {}
}

Future<FakeSourceManager> _open(
  WidgetTester tester, {
  SourceDiscovery discovery = const StaticSourceDiscovery([_nas]),
}) async {
  setSurface(tester, const Size(1280, 900));
  late FakeSourceManager manager;
  final services = await demoServices(
    discovery: discovery,
    sourceManager: (library) => manager = FakeSourceManager(library),
  );
  await tester.pumpWidget(testApp(services, section: Section.settings));
  await settle(tester);
  await tester.tap(find.text(en.addSourceTitle).first);
  await settle(tester, 4);
  return manager;
}

Future<void> _submit(WidgetTester tester) async {
  await showClear(tester, find.byKey(const ValueKey('source-submit')));
  await tester.tap(find.byKey(const ValueKey('source-submit')));
  await settle(tester, 8);
}

void main() {
  setUpAll(loadAppFonts);

  test('DLNA servers and playlists are sources without a login', () {
    for (final t in [SourceType.dlna, SourceType.playlist]) {
      expect(SourceType.available, contains(t));
      expect(t.indexable, isTrue);
      expect(t.openSource, isTrue);
      expect(SourceType.fromCoreKind(t.coreKind), t);
    }
    expect(SourceType.dlna.coreKind, 'dlna');
    expect(SourceType.playlist.coreKind, 'playlist');
    expect(SourceType.webdav.openSource, isFalse);
  });

  test('DLNA and playlist addresses', () {
    expect(
      dlnaAddress('192.168.1.20:8200/rootDesc.xml').address,
      'http://192.168.1.20:8200/rootDesc.xml',
    );
    expect(dlnaAddress('').error, SourceFormError.urlEmpty);
    expect(
      dlnaAddress('http://u:p@nas/rootDesc.xml').error,
      SourceFormError.credentialsInAddress,
    );
    expect(
      playlistAddress('https://cdn.example/films.m3u8').address,
      'https://cdn.example/films.m3u8',
    );
    expect(
      playlistAddress('/home/media/films.m3u').address,
      '/home/media/films.m3u',
    );
    expect(
      playlistAddress(r'C:\Media\films.m3u').address,
      r'C:\Media\films.m3u',
    );
    expect(playlistAddress('films.m3u').error, SourceFormError.playlistAddress);
    expect(
      playlistAddress('ftp://h/films.m3u').error,
      SourceFormError.urlScheme,
    );
    expect(
      playlistDisplay('m3u+file:///home/media/films.m3u'),
      Uri.parse('file:///home/media/films.m3u').toFilePath(),
    );
    expect(playlistDisplay('https://a/b.m3u'), 'https://a/b.m3u');
  });

  test('DLNA servers join the mDNS shares while the list is open', () async {
    final core = _FakeCore();
    var searches = 0;
    final discovery = CoreSourceDiscovery(
      core,
      kinds: const [CoreServiceKind.smb],
      lanSearch: () async {
        searches++;
        return [_nas];
      },
      searchInterval: const Duration(milliseconds: 50),
    );
    final seen = <List<DiscoveredSource>>[];
    final sub = discovery.watch().listen(seen.add);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    core.emit([
      CoreDiscoveredService(
        kind: CoreServiceKind.smb,
        instance: 'Share',
        name: 'Share',
        host: 'nas.local',
        port: 445,
        addresses: const ['192.168.1.20'],
        url: 'smb://192.168.1.20/',
        needsSetup: false,
      ),
    ]);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    final last = seen.last;
    expect(last.map((d) => d.type), [SourceType.smb, SourceType.dlna]);
    expect(last.last.url, _nas.url);
    expect(searches, greaterThan(1), reason: 'searched again while open');
    await sub.cancel();
    final after = searches;
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(searches, after, reason: 'no searches after the list closed');
  });

  testWidgets('a DLNA server found on the network is added in one step', (
    tester,
  ) async {
    final manager = await _open(tester);
    expect(find.text('Living-room NAS'), findsOneWidget);
    expect(find.text('DLNA · 192.168.1.20'), findsOneWidget);
    await tester.tap(find.text('Living-room NAS'));
    await settle(tester, 8);
    // Open to the home network: one press adds it, nothing is asked
    // (DSN-054).
    final d = manager.drafts.single;
    expect(d.type, SourceType.dlna);
    expect(d.name, 'Living-room NAS');
    expect(d.address, 'http://192.168.1.20:8200/rootDesc.xml');
    expect(d.username, isNull);
    expect(d.password, isNull);
    expect(d.sync, SourceSyncMode.off);
  });

  testWidgets('an M3U playlist is added by link', (tester) async {
    final manager = await _open(tester);
    await pickSourceKind(tester, SourceType.playlist);
    await settle(tester, 4);
    expect(find.text(en.sourcesPlaylistAddress), findsOneWidget);
    expect(find.byKey(const ValueKey('source-playlist-pick')), findsOneWidget);
    expect(find.byKey(const ValueKey('source-password')), findsNothing);

    await tester.enterText(
      find.byKey(const ValueKey('source-url')),
      'films.m3u',
    );
    await _submit(tester);
    expect(find.text(en.sourcesFormErrorPlaylist), findsOneWidget);
    expect(manager.drafts, isEmpty);

    await tester.enterText(
      find.byKey(const ValueKey('source-url')),
      'https://cdn.example/lists/films.m3u8',
    );
    await _submit(tester);
    final d = manager.drafts.single;
    expect(d.type, SourceType.playlist);
    expect(d.address, 'https://cdn.example/lists/films.m3u8');
    expect(d.name, 'films');
    expect(d.password, isNull);
  });

  // BUG-511: Android and iOS give a copy in the cache.
  group('a playlist file picked on a phone', () {
    late Directory dir;
    late File picked;
    late PickedPlaylists before;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('pa-playlist-');
      picked = File('${dir.path}/cache/file_picker/1/family.m3u')
        ..createSync(recursive: true)
        ..writeAsStringSync('#EXTM3U');
      before = PickedPlaylists.instance;
      PickedPlaylists.instance = PickedPlaylists(
        home: () async => Directory('${dir.path}/files'),
        copies: true,
      );
    });
    tearDown(() {
      PickedPlaylists.instance = before;
      dir.deleteSync(recursive: true);
    });

    test(
      'is kept when the cache is cleared, and goes with its source',
      () async {
        final lists = PickedPlaylists.instance;
        final one = await lists.keep(picked.path);
        final two = await lists.keep(picked.path);
        expect(one, isNot(two), reason: 'two files of one name');
        expect(await lists.keep(one), one);
        Directory('${dir.path}/cache').deleteSync(recursive: true);
        expect(File(one).readAsStringSync(), '#EXTM3U');
        expect(lists.shown(one), 'family.m3u');
        expect(lists.shown('/sdcard/films.m3u'), '/sdcard/films.m3u');
        await lists.forget(one);
        expect(File(one).existsSync(), isFalse);
        expect(File(two).existsSync(), isTrue);
        // Never a file that is not a copy of ours.
        final own = File('${dir.path}/films.m3u')..writeAsStringSync('');
        await lists.forget(own.path);
        expect(own.existsSync(), isTrue);
      },
    );

    testWidgets('shows its name in the form, not a folder of the app', (
      tester,
    ) async {
      FilePickerPlatform.instance = _Window(picked.path);
      final manager = await _open(tester);
      await pickSourceKind(tester, SourceType.playlist);
      await settle(tester, 4);
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('source-playlist-pick')));
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await settle(tester, 4);
      expect(find.text('family.m3u'), findsOneWidget);
      await _submit(tester);
      final d = manager.drafts.single;
      expect(
        d.address,
        startsWith(p.join('${dir.path}/files', 'playlists', 'list-')),
      );
      expect(d.name, 'family');
    });
  });
}
