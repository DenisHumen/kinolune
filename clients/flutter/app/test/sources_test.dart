// SPDX-License-Identifier: MPL-2.0
//
// UI-005: the Sources screen, the add flow and its forms (local folder, SMB,
// WebDAV), and readable error texts from the core's error codes.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/errors/friendly_errors.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_offline.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/offline/offline_downloads.dart';
import 'package:kinolune/platform/folder_access.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/platform/storage_access.dart';
import 'package:kinolune/screens/add_source_dialog.dart';
import 'package:kinolune/screens/sources_screen.dart';
import 'package:kinolune/screens/ways_row.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/form_window.dart';
import 'package:kinolune/sources/discovery.dart';
import 'package:kinolune/sources/source_address.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/sources/source_text.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

final en = lookupAppLocalizations(const Locale('en'));
final ru = lookupAppLocalizations(const Locale('ru'));

FakeSourceManager _fake(AppServices s) => s.sourceManager as FakeSourceManager;

Future<AppServices> _openAdd(
  WidgetTester tester, {
  bool reduced = false,
  SourceDiscovery discovery = const NoSourceDiscovery(),
  // UI-028: these tests cover the plain SMB form, the fallback of the
  // step-by-step setup (smb_setup_test.dart).
  bool sourcesSmbSetup = false,
}) async {
  setSurface(tester, const Size(1280, 900));
  final services = await demoServices(
    reducedSources: reduced,
    discovery: discovery,
  );
  if (!reduced) _fake(services).browseSmb = sourcesSmbSetup;
  await tester.pumpWidget(testApp(services, section: Section.settings));
  await settle(tester);
  await tester.tap(find.text(en.addSourceTitle).first);
  await settle(tester, 4);
  return services;
}

Future<void> _pick(WidgetTester tester, String kind) async {
  await tester.tap(find.text(kind));
  await settle(tester, 4);
}

Future<void> _enter(WidgetTester tester, String key, String text) async {
  await tester.ensureVisible(find.byKey(ValueKey(key)));
  await tester.enterText(find.byKey(ValueKey(key)), text);
  await tester.pump();
}

Future<void> _tapText(WidgetTester tester, String text) async {
  await tester.ensureVisible(find.text(text));
  await tester.pump();
  await tester.tap(find.text(text));
  await settle(tester, 4);
}

Future<void> _submit(WidgetTester tester) async {
  await tester.ensureVisible(find.byKey(const ValueKey('source-submit')));
  await tester.tap(find.byKey(const ValueKey('source-submit')));
  await settle(tester, 8);
}

Future<void> _openSourcesScreen(WidgetTester tester) async {
  await tester.ensureVisible(find.text(en.sourcesManage));
  await settle(tester, 2);
  await tester.tap(find.text(en.sourcesManage));
  await settle(tester, 8);
}

class _Folders extends FolderAccess {
  String? answer;
  int asked = 0;

  @override
  Future<String?> pick({String? title}) async {
    asked++;
    return answer;
  }
}

class _Access extends StorageAccess {
  StorageAnswer answer = StorageAnswer.denied;
  int opened = 0;

  @override
  Future<StorageAnswer> ask() async => answer;

  @override
  Future<StorageAnswer> check() async => answer;

  @override
  bool needs(String path) => path.startsWith('/srv/');

  @override
  Future<void> openSettings() async => opened++;
}

void main() {
  setUpAll(loadAppFonts);

  group('error codes → readable text', () {
    test('bridge codes', () {
      expect(
        classifySourceError('not_found', 'source 4 not found'),
        SourceErrorCode.sourceMissing,
      );
      expect(
        classifySourceError('invalid', 'invalid source: x'),
        SourceErrorCode.invalidSettings,
      );
      expect(
        classifySourceError('secrets', 'secret store: locked'),
        SourceErrorCode.secretStore,
      );
    });

    test('pa-vfs kinds inside the message', () {
      const cases = {
        'source 2: authentication failed: STATUS_LOGON_FAILURE':
            SourceErrorCode.authFailed,
        'source 2: permission denied: /x': SourceErrorCode.permissionDenied,
        'source 2: source unavailable: connection refused':
            SourceErrorCode.unreachable,
        'source 2: timed out: 30 s': SourceErrorCode.timedOut,
        'source 2: not found: /media/Movies': SourceErrorCode.pathNotFound,
        'source 2: not a directory: /a.mkv': SourceErrorCode.notADirectory,
        'source 2: invalid path: a<b': SourceErrorCode.invalidPath,
        'source 2: unsupported: libsmb2 not found': SourceErrorCode.unsupported,
        'source 2: error: boom': SourceErrorCode.other,
      };
      for (final MapEntry(:key, :value) in cases.entries) {
        expect(classifySourceError('unreachable', key), value, reason: key);
      }
    });

    test('what the system loader says is not shown under «Details»', () {
      expect(
        sourceErrorDetail(
          'unsupported: libsmb2 not found (set PA_SMB2_LIB): cannot load '
          'libsmb2.dylib: dlopen(libsmb2.dylib, 0x0005): tried: ...',
        ),
        isNull,
      );
      expect(
        sourceErrorDetail('cannot load /opt/x/libsmb2.so.4: no such file'),
        isNull,
      );
      expect(sourceErrorDetail('connection refused'), 'connection refused');
    });

    test('stored status errors (check and scan)', () {
      expect(
        classifySourceMessage('authentication failed: bad password'),
        SourceErrorCode.authFailed,
      );
      expect(
        classifySourceMessage('folder not found: /mnt/usb'),
        SourceErrorCode.pathNotFound,
      );
      expect(
        classifySourceMessage('no local path for this source'),
        SourceErrorCode.notIndexable,
      );
      // BUG-453: the server went away in the middle of an answer.
      expect(
        classifySourceMessage('connection closed before the response'),
        SourceErrorCode.unreachable,
      );
      // The earliest kind wins over words in the path.
      expect(
        classifySourceMessage('timed out: /not found/x'),
        SourceErrorCode.timedOut,
      );
    });

    test('every code has its own text in ru and en', () {
      for (final l in [en, ru]) {
        final texts = {
          for (final c in SourceErrorCode.values) sourceErrorText(l, c),
        };
        expect(texts, hasLength(SourceErrorCode.values.length));
        expect(texts.every((t) => t.length > 20), isTrue);
      }
      expect(
        sourceErrorText(ru, SourceErrorCode.authFailed),
        'Неверное имя пользователя или пароль, либо у пользователя нет '
        'доступа.',
      );
      for (final e in SourceFormError.values) {
        expect(sourceFormErrorText(ru, e), isNotEmpty);
      }
    });

    test('an error is current until a later success', () {
      final t0 = DateTime(2026, 11, 14, 10);
      final failed = SourceStatusInfo(
        online: false,
        checkedAt: t0,
        lastError: 'timed out: x',
        lastErrorAt: t0,
      );
      expect(failed.currentError, 'timed out: x');
      final rechecked = SourceStatusInfo(
        online: true,
        checkedAt: t0.add(const Duration(minutes: 1)),
        lastError: 'timed out: x',
        lastErrorAt: t0,
      );
      expect(rechecked.currentError, isNull);
      final rescanned = SourceStatusInfo(
        lastScanStartedAt: t0.add(const Duration(minutes: 2)),
        lastError: 'folder not found: /a',
        lastErrorAt: t0,
      );
      expect(rescanned.currentError, isNull);
    });

    test('speeds and relative times', () {
      expect(formatSpeed(en, 12300000), '12.3 MB/s');
      expect(formatSpeed(ru, 12300000), '12,3 МБ/с');
      expect(formatSpeed(en, 850000), '850.0 KB/s');
      final now = DateTime(2026, 11, 14, 12);
      String ago(Duration d) => formatAgo(ru, now.subtract(d), now: now);
      expect(ago(const Duration(seconds: 10)), 'только что');
      expect(ago(const Duration(minutes: 5)), '5 минут назад');
      expect(ago(const Duration(hours: 2)), '2 часа назад');
      expect(ago(const Duration(days: 21)), '21 день назад');
    });
  });

  group('form rules', () {
    test('local folder', () {
      expect(localAddress('  ').error, SourceFormError.folderEmpty);
      expect(localAddress('Videos').error, SourceFormError.folderNotAbsolute);
      expect(localAddress('/srv/media ').address, '/srv/media');
      expect(localAddress(r'D:\Movies').address, r'D:\Movies');
    });

    test('SMB address from fields or a pasted address', () {
      expect(
        smbAddress(
          host: 'nas.local',
          share: '/media/',
          folder: 'Movies/',
        ).address,
        'smb://nas.local/media/Movies',
      );
      expect(
        smbAddress(host: r'\\nas\media\Kids', share: '').address,
        'smb://nas/media/Kids',
      );
      expect(
        smbAddress(host: 'smb://nas/media', share: '').address,
        'smb://nas/media',
      );
      expect(smbAddress(host: '', share: 'x').error, SourceFormError.hostEmpty);
      expect(
        smbAddress(host: 'nas', share: '').error,
        SourceFormError.shareEmpty,
      );
      expect(
        smbAddress(host: 'anna@nas', share: 'x').error,
        SourceFormError.credentialsInAddress,
      );
    });

    test('WebDAV URL and certificate pin', () {
      expect(webdavAddress('nas.local/dav').address, 'https://nas.local/dav');
      expect(webdavAddress('http://nas:8080/').address, 'http://nas:8080/');
      expect(webdavAddress('').error, SourceFormError.urlEmpty);
      expect(webdavAddress('ftp://nas/x').error, SourceFormError.urlScheme);
      expect(
        webdavAddress('https://anna:pw@nas/dav').error,
        SourceFormError.credentialsInAddress,
      );
      expect(tlsPin(''), isNull);
      final hex = List.filled(32, 'aB').join();
      expect(tlsPin('SHA256:$hex')!.address, 'sha256:${hex.toLowerCase()}');
      final colons = List.filled(32, 'ab').join(':');
      expect(tlsPin(colons)!.address, 'sha256:${'ab' * 32}');
      expect(tlsPin('abc')!.error, SourceFormError.tlsPin);
    });

    // BUG-425: after a power cut, say, and not «wrong password».
    test('an ended sign-in asks to sign in again', () {
      for (final raw in const [
        'source 3: authentication failed: sign-in needed: '
            'refresh token reused; session revoked',
        'authentication failed: not signed in to the Kinolune server; '
            'sign in again',
        'authentication failed: sign-in needed: unknown refresh token',
      ]) {
        expect(classifySourceMessage(raw), SourceErrorCode.signedOut);
      }
      expect(
        classifySourceMessage(
          'authentication failed: sign-in needed: wrong name or password',
        ),
        SourceErrorCode.authFailed,
      );
    });

    // SRV-029: a server that was set up anew, at home and away from home.
    test('another certificate is said as such, never as "switched off"', () {
      for (final raw in const [
        'source 2: permission denied: untrusted certificate: sha256:00aa',
        'source 2: source unavailable: invalid peer certificate: '
            'ApplicationVerificationFailure (server_off)',
      ]) {
        final code = classifySourceMessage(raw);
        expect(code, SourceErrorCode.certificateChanged, reason: raw);
        expect(sourceErrorFix(code), ErrorFix.editSource);
      }
    });

    test('SFTP and FTP addresses (NET-006)', () {
      expect(sftpAddress('nas.local/srv').address, 'sftp://nas.local/srv');
      expect(sftpAddress('sftp://nas:2222').address, 'sftp://nas:2222');
      expect(sftpAddress('').error, SourceFormError.urlEmpty);
      expect(sftpAddress('ftp://nas/x').error, SourceFormError.serverScheme);
      expect(
        sftpAddress('sftp://anna:pw@nas/').error,
        SourceFormError.credentialsInAddress,
      );
      expect(ftpAddress('nas/video').address, 'ftp://nas/video');
      expect(ftpAddress('ftpes://nas/video').address, 'ftpes://nas/video');
      expect(ftpAddress('ftps://nas:990').address, 'ftps://nas:990');
      expect(ftpAddress('sftp://nas').error, SourceFormError.serverScheme);
      expect(ftpAddress('ftp://').error, SourceFormError.serverScheme);
      expect(
        nfsAddress('nas:/volume1/Video').address,
        'nfs://nas/volume1/Video',
      );
      expect(nfsAddress('nas/srv').address, 'nfs://nas/srv');
      expect(nfsAddress('nfs://nas:2050/srv').address, 'nfs://nas:2050/srv');
      expect(nfsAddress('nfs://[fd00::1]/a').address, 'nfs://[fd00::1]/a');
      expect(nfsAddress('smb://nas/a').error, SourceFormError.serverScheme);
      expect(nfsAddress('').error, SourceFormError.urlEmpty);
      for (final user in ['', '1000', ' 1026:100 ']) {
        expect(isNfsUser(user), isTrue, reason: user);
      }
      for (final user in ['anna', '1000:', '-1', '1:2:3']) {
        expect(isNfsUser(user), isFalse, reason: user);
      }
      expect(
        classifySourceMessage(
          'source 3: authentication failed: nas:22: the SSH host key changed',
        ),
        SourceErrorCode.hostKeyChanged,
      );
      expect(
        classifySourceMessage(
          'source 3: unsupported: nas:22: the server offers only an RSA '
          'host key, and RSA keys are turned off in the settings',
        ),
        SourceErrorCode.rsaDisabled,
      );
    });

    test('suggested names', () {
      expect(suggestSourceName('/home/me/Videos/'), 'Videos');
      expect(suggestSourceName('smb://nas/media/Movies'), 'Movies');
      expect(suggestSourceName('https://nas.local/'), 'nas.local');
      expect(suggestSourceName(r'C:\Media\Films'), 'Films');
    });
  });

  group('add flow', () {
    testWidgets('asks for the place first; what cannot be added is not there', (
      tester,
    ) async {
      await _openAdd(tester);
      Finder key(String k) => find.byKey(ValueKey(k));
      // DSN-054: places in plain words, protocols one step further.
      for (final p in ['local', 'network', 'server', 'playlist']) {
        expect(key('source-place-$p'), findsOneWidget, reason: p);
      }
      expect(find.text(en.sourcesTypeWebdav), findsNothing);
      // NET-017: no cloud clients in the demo services, so no clouds.
      expect(key('source-place-cloud'), findsNothing);
      // No discovery backend: no "On this network" section.
      expect(find.text(en.sourcesAddDiscovered), findsNothing);

      await tester.tap(key('source-place-network'));
      await settle(tester, 6);
      for (final t in ['smb', 'webdav', 'nfs', 'sftp', 'ftp']) {
        expect(key('source-kind-$t'), findsOneWidget, reason: t);
      }
      await tester.tap(key('form-back'));
      await settle(tester, 6);
      await tester.tap(key('source-place-server'));
      await settle(tester, 6);
      expect(key('source-kind-subsonic'), findsOneWidget);
      // NET-012, NET-014, NET-015: Plex, Jellyfin and Emby need the core's
      // clients, which demo services lack.
      for (final t in ['plex', 'jellyfin', 'emby', 'kinolune']) {
        expect(key('source-kind-$t'), findsNothing, reason: t);
      }
      expect(find.text(en.sourcesUnavailableReduced), findsNothing);
    });

    testWidgets('discovered shares come first and prefill the form', (
      tester,
    ) async {
      await _openAdd(
        tester,
        discovery: const StaticSourceDiscovery([
          DiscoveredSource(
            type: SourceType.smb,
            name: 'Living room NAS',
            host: 'nas.local',
          ),
        ]),
      );
      final found = tester.getTopLeft(find.text('Living room NAS')).dy;
      final manual = tester.getTopLeft(find.text(en.sourcesPlaceWhere)).dy;
      expect(found, lessThan(manual));
      await _pick(tester, 'Living room NAS');
      final host = tester.widget<TextField>(
        find.byKey(const ValueKey('source-host')),
      );
      expect(host.controller!.text, 'nas.local');
    });

    testWidgets('BUG-616: sources of one name show their servers', (t) async {
      setSurface(t, const Size(412, 892), dpr: 2);
      final s = await demoServices();
      for (final (type, address) in [
        (SourceType.sftp, 'sftp://anna@nas.local:2222/media'),
        (SourceType.ftp, 'ftp://box.local/media'),
      ]) {
        await s.createSource(
          SourceDraft(type: type, name: 'media', address: address),
        );
      }
      await s.createSource(
        const SourceDraft(
          type: SourceType.webdav,
          name: 'dav',
          address: 'https://dav.local/dav',
        ),
      );
      await t.pumpWidget(testApp(s, formFactor: FormFactor.phone));
      await settle(t, 4);
      unawaited(
        t
            .state<NavigatorState>(find.byType(Navigator).first)
            .push(
              MaterialPageRoute<void>(builder: (_) => const SourcesScreen()),
            ),
      );
      await settle(t, 6);
      expect(find.textContaining('sftp://nas.local:2222'), findsOneWidget);
      expect(find.textContaining('ftp://box.local'), findsOneWidget);
      expect(find.textContaining('anna'), findsNothing);
      expect(find.textContaining('https://dav.local'), findsNothing);
      // BUG-623: the same words where one of them is picked.
      final l = lookupAppLocalizations(const Locale('en'));
      final places = {
        for (final m in s.managedSources)
          m.name: sourceTwinPlace(l, m, s.managedSources),
      };
      expect(places['dav'], isNull);
      expect([
        for (final m in s.managedSources)
          if (m.name == 'media') sourceTwinPlace(l, m, s.managedSources),
      ], containsAll(['sftp://nas.local:2222', 'ftp://box.local']));
    });

    testWidgets('a film on two servers of one name says which is which, and so '
        'does the question before one is removed (BUG-817)', (t) async {
      final s = await demoServices();
      for (final port in [18487, 18488]) {
        await s.createSource(
          SourceDraft(
            type: SourceType.webdav,
            name: 'Cinema',
            address: 'https://home.local:$port/media',
          ),
        );
      }
      final twins = [
        for (final m in s.managedSources)
          if (m.name == 'Cinema') m,
      ];
      expect(twins, hasLength(2));
      await t.pumpWidget(testApp(s));
      await settle(t, 4);
      final nav = t.state<NavigatorState>(find.byType(Navigator).first);
      final ways = [
        for (final m in twins)
          MediaWay(
            id: m.id,
            sourceName: m.name,
            sourceId: m.id,
            filePath: '${m.address}/Film.mkv',
          ),
        const MediaWay(id: 'x', sourceName: 'NAS', filePath: '/nas/Film.mkv'),
      ];
      unawaited(
        nav.push(
          MaterialPageRoute<void>(
            builder: (_) => Scaffold(
              body: WaysRow(
                item: LibraryItem(
                  id: 'm1',
                  kind: ItemKind.movie,
                  title: 'Film',
                  filePath: '/nas/Film.mkv',
                  addedAt: DateTime(2026),
                ),
                version: MediaVersion(
                  id: '1',
                  label: '1080p',
                  filePath: '/nas/Film.mkv',
                  ways: ways,
                ),
                labelWidth: 120,
              ),
            ),
          ),
        ),
      );
      await settle(t, 6);
      expect(find.text('Cinema · home.local:18487'), findsOneWidget);
      expect(find.text('Cinema · home.local:18488'), findsOneWidget);
      expect(find.text('NAS'), findsOneWidget);
      unawaited(askRemoveSource(t.element(find.byType(WaysRow)), twins.last));
      await settle(t, 6);
      expect(
        find.textContaining('Cinema · https://home.local:18488'),
        findsOneWidget,
      );
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    test('BUG-615: a whole server found again is known', () {
      const dlna = DiscoveredSource(
        type: SourceType.dlna,
        name: 'TV box',
        host: '192.168.1.40',
        url: 'http://192.168.1.40:8200/rootDesc.xml',
        stableName: 'uuid:1',
      );
      const jellyfin = DiscoveredSource(
        type: SourceType.jellyfin,
        name: 'Home',
        host: '192.168.1.41',
        url: 'http://192.168.1.41:8096',
      );
      const smb = DiscoveredSource(
        type: SourceType.smb,
        name: 'NAS',
        host: '192.168.1.42',
        url: 'smb://192.168.1.42/',
      );
      const known = [
        ManagedSource(
          id: '1',
          name: 'TV box',
          type: SourceType.dlna,
          address: 'http://192.168.1.40:8200/rootDesc.xml',
        ),
        ManagedSource(
          id: '2',
          name: 'Home',
          type: SourceType.jellyfin,
          address: 'http://192.168.1.41:8096',
          username: 'anna',
        ),
        ManagedSource(
          id: '3',
          name: 'Films',
          type: SourceType.smb,
          address: 'smb://192.168.1.42/films',
        ),
      ];
      expect(foundAlready(known, dlna), isTrue);
      expect(foundAlready(known, jellyfin), isTrue);
      // The computer may share more folders.
      expect(foundAlready(known, smb), isFalse);
      expect(foundAlready(known.skip(2), dlna), isFalse);
    });

    testWidgets('discovered shares prefill the address the core built', (
      tester,
    ) async {
      // NET-020: the core's URL uses the IP (`.local` does not resolve on
      // Android); plain `_webdav._tcp` is HTTP.
      await _openAdd(
        tester,
        discovery: const StaticSourceDiscovery([
          DiscoveredSource(
            type: SourceType.smb,
            name: 'Samba box',
            host: 'samba.local',
            port: 4450,
            url: 'smb://192.168.1.20:4450/',
          ),
          DiscoveredSource(
            type: SourceType.webdav,
            name: 'DAV box',
            host: 'dav.local',
            port: 8080,
            path: '/dav',
            secure: false,
          ),
        ]),
      );
      await _pick(tester, 'Samba box');
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('source-host')))
            .controller!
            .text,
        '192.168.1.20:4450',
      );
      await tester.tap(find.byKey(const ValueKey('form-back')));
      await settle(tester, 4);
      await _pick(tester, 'DAV box');
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('source-url')))
            .controller!
            .text,
        'http://dav.local:8080/dav',
      );
    });

    testWidgets('folder form validates the path', (tester) async {
      final services = await _openAdd(tester);
      await pickSourceKind(tester, SourceType.local);
      await _submit(tester);
      expect(find.text(en.addSourceErrorNoFolder), findsOneWidget);
      await _enter(tester, 'source-folder', 'Videos');
      await _submit(tester);
      expect(
        find.text(en.sourcesFormErrorFolderNotAbsolute(folderExample())),
        findsOneWidget,
      );
      await _enter(tester, 'source-folder', '/srv/films/');
      await _submit(tester);
      final draft = _fake(services).drafts.single;
      expect(draft.type, SourceType.local);
      expect(draft.address, '/srv/films/');
      expect(draft.name, 'films');
      expect(draft.password, isNull);
      expect(services.sources.any((s) => s.path == '/srv/films/'), isTrue);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('a phone chooses the folder, no path to type (BUG-602)', (
      tester,
    ) async {
      final folders = _Folders();
      FolderAccess.instance = folders;
      addTearDown(() => FolderAccess.instance = FolderAccess());
      final services = await _openAdd(tester);
      await pickSourceKind(tester, SourceType.local);
      expect(find.text(en.addSourcePickerTitle), findsOneWidget);
      // Closed without a choice: the field says what is missing.
      await _submit(tester);
      expect(folders.asked, 1);
      expect(find.text(en.addSourceErrorNoFolder), findsOneWidget);

      folders.answer = '/storage/emulated/0/Movies';
      await tester.tap(find.byKey(const ValueKey('source-folder')));
      await settle(tester, 4);
      expect(find.text('${en.devicesThisDeviceTag} / Movies'), findsOneWidget);
      expect(find.text(en.addSourceErrorNoFolder), findsNothing);
      await _submit(tester);
      expect(_fake(services).drafts.single.address, folders.answer);
      expect(folders.asked, 2);
    });

    testWidgets('Android no longer asks for access: a way into its settings '
        '(BUG-469)', (tester) async {
      final access = _Access();
      StorageAccess.instance = access;
      addTearDown(() => StorageAccess.instance = const StorageAccess());
      final services = await _openAdd(tester);
      await pickSourceKind(tester, SourceType.local);
      FolderAccess.instance = _Folders()..answer = '/srv/films';
      addTearDown(() => FolderAccess.instance = FolderAccess());
      await tester.tap(find.byKey(const ValueKey('source-folder')));
      await settle(tester, 4);
      const settings = ValueKey('source-open-settings');

      // Refused once: the next press asks again.
      await _submit(tester);
      expect(find.text(en.addSourceErrorPermission), findsOneWidget);
      expect(find.byKey(settings), findsNothing);

      access.answer = StorageAnswer.onlyInSettings;
      await _submit(tester);
      await tester.tap(find.byKey(settings));
      expect(access.opened, 1);
      expect(_fake(services).drafts, isEmpty);

      // Android 14 «only some videos» (BUG-470).
      access.answer = StorageAnswer.someFiles;
      await _submit(tester);
      expect(find.text(en.addSourceErrorSomeFiles), findsOneWidget);
      expect(find.byKey(settings), findsOneWidget);
      expect(_fake(services).drafts, isEmpty);

      access.answer = StorageAnswer.allowed;
      await _submit(tester);
      expect(_fake(services).drafts.single.address, '/srv/films');

      // The right is taken away later: the source says it itself (BUG-471).
      access.answer = StorageAnswer.denied;
      await _openSourcesScreen(tester);
      expect(find.text(en.addSourceErrorPermission), findsOneWidget);
      final open = find.text(en.addSourceOpenSettings);
      await tester.ensureVisible(open);
      await settle(tester, 2);
      await tester.tap(open);
      expect(access.opened, 2);

      // Back from the settings with the right given.
      access.answer = StorageAnswer.allowed;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle(tester, 4);
      expect(open, findsNothing);
    }, skip: Platform.isWindows);

    testWidgets('SMB form: address, login, options, password in keystore', (
      tester,
    ) async {
      final services = await _openAdd(tester);
      await pickSourceKind(tester, SourceType.smb);
      await _submit(tester);
      expect(find.text(en.sourcesFormErrorHostEmpty), findsOneWidget);
      await _enter(tester, 'source-host', 'nas.local');
      await _submit(tester);
      expect(find.text(en.sourcesFormErrorShareEmpty), findsOneWidget);
      await _enter(tester, 'source-share', 'media');
      await _enter(tester, 'source-subfolder', 'Movies');
      expect(
        find.text(en.sourcesFormAddress('smb://nas.local/media/Movies')),
        findsOneWidget,
      );
      await _enter(tester, 'source-user', 'viewer');
      await _enter(tester, 'source-password', 's3cret');
      await _tapText(tester, en.sourcesFormAdvanced);
      await _enter(tester, 'source-domain', 'HOME');
      await _tapText(tester, en.sourcesFormSmbVersionSmb3);
      await _tapText(tester, en.sourcesFormEncryptionRequired);
      await _submit(tester);

      // BUG-793: shared with the other devices only once it opened.
      final [d, shared] = _fake(services).drafts;
      expect(d.sync, SourceSyncMode.off);
      expect(shared.sync, SourceSyncMode.password);
      expect(shared.password, isNull);
      expect(d.type, SourceType.smb);
      expect(d.address, 'smb://nas.local/media/Movies');
      expect(d.name, 'Movies');
      expect(d.username, 'viewer');
      expect(d.password, 's3cret');
      expect(d.smb.domain, 'HOME');
      expect(d.smb.version, 'smb3');
      expect(d.smb.encryption, 'required');
      expect(d.toString(), isNot(contains('s3cret')));
      final smb = services.sources.firstWhere((s) => s.kind == SourceKind.smb);
      // LIB-018: the password lives in the core's secret store only.
      expect(services.managedSource(smb.id)!.hasPassword, isTrue);
      expect(await services.secureStore.read('smb_password_${smb.id}'), isNull);
    });

    testWidgets('WebDAV form: URL and pin rules; indexed like SMB', (
      tester,
    ) async {
      final services = await _openAdd(tester);
      await pickSourceKind(tester, SourceType.webdav);
      expect(find.text(en.sourcesNotIndexable), findsNothing);
      expect(find.text(en.addSourceSubmit), findsOneWidget); // add and scan
      await _enter(tester, 'source-url', 'https://anna:pw@nas/dav');
      await _submit(tester);
      expect(find.text(en.sourcesFormErrorCredentials), findsOneWidget);
      await _enter(tester, 'source-url', 'nas.local/dav/media');
      await _tapText(tester, en.sourcesFormAdvanced);
      await _enter(tester, 'source-tls-pin', '12:34');
      await _submit(tester);
      expect(find.text(en.sourcesFormErrorTlsPin), findsOneWidget);
      expect(_fake(services).drafts, isEmpty);
      await _enter(tester, 'source-tls-pin', 'f' * 64);
      await _submit(tester);
      final d = _fake(services).drafts.last;
      expect(d.sync, SourceSyncMode.password);
      expect(d.type, SourceType.webdav);
      expect(d.address, 'https://nas.local/dav/media');
      expect(d.tlsPin, 'sha256:${'f' * 64}');
      expect(d.scanIntoLibrary, isTrue);
      expect(d.autoScan, isTrue);
      await settle(tester, 4);
    });

    testWidgets('a wrong password is told in the form, nothing is added', (
      tester,
    ) async {
      final services = await _openAdd(tester);
      final fake = _fake(services)
        ..checkError = const SourceException(
          SourceErrorCode.authFailed,
          'authentication failed: /: no',
        );
      final had = services.sources.length;
      await pickSourceKind(tester, SourceType.webdav);
      await _enter(tester, 'source-url', 'nas.local/dav');
      await _submit(tester);
      expect(find.text(en.sourcesErrorAuth), findsOneWidget);
      expect(find.text(en.addSourceSubmit), findsOneWidget);
      expect(services.sources, hasLength(had));
      expect(await fake.list(), hasLength(had));
      fake.checkError = null;
      await _submit(tester);
      expect(find.text(en.sourcesErrorAuth), findsNothing);
      expect(services.sources, hasLength(had + 1));
      await settle(tester, 4);
    });

    testWidgets('a server that is off may be added all the same', (
      tester,
    ) async {
      final services = await _openAdd(tester);
      _fake(services).checkError = const SourceException(
        SourceErrorCode.unreachable,
        'source unavailable: nas.local',
      );
      final had = services.sources.length;
      await pickSourceKind(tester, SourceType.webdav);
      await _enter(tester, 'source-url', 'nas.local/dav');
      await _submit(tester);
      expect(find.text(en.sourcesErrorUnreachable), findsOneWidget);
      expect(services.sources, hasLength(had));
      // Another address is a new question.
      await _enter(tester, 'source-url', 'nas2.local/dav');
      expect(find.text(en.sourcesFormAddAnyway), findsNothing);
      await _enter(tester, 'source-url', 'nas.local/dav');
      expect(find.text(en.sourcesFormAddAnyway), findsOneWidget);
      await _submit(tester);
      expect(services.sources, hasLength(had + 1));
      await settle(tester, 4);
    });

    testWidgets('SFTP form: address, key login, host key (NET-006)', (
      tester,
    ) async {
      final services = await _openAdd(tester);
      await pickSourceKind(tester, SourceType.sftp);
      expect(find.text(en.sourcesFormSftpUrlHelper), findsOneWidget);
      await _enter(tester, 'source-url', 'ftp://nas/media');
      await _submit(tester);
      expect(find.text(en.sourcesFormErrorServerScheme), findsOneWidget);
      await _enter(tester, 'source-url', 'nas.local/srv/media');
      await _enter(tester, 'source-user', 'anna');
      await _enter(tester, 'source-password', 'key-phrase');
      await _tapText(tester, en.sourcesFormAdvanced);
      const key =
          '-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\n'
          '-----END OPENSSH PRIVATE KEY-----';
      await _enter(tester, 'source-ssh-key', key);
      await _submit(tester);
      final d = _fake(services).drafts.first;
      expect(d.type, SourceType.sftp);
      expect(d.address, 'sftp://nas.local/srv/media');
      expect(d.username, 'anna');
      expect(d.password, 'key-phrase');
      expect(d.sshPrivateKey, key);
      // Empty: the first connect stores the server's key.
      expect(d.sshHostKey, '');
      expect(d.scanIntoLibrary, isTrue);
      expect(d.toString(), isNot(contains('PRIVATE')));
      expect(d.toString(), isNot(contains('key-phrase')));
      await settle(tester, 4);
    });

    testWidgets('RSA keys setting reaches the source manager (NET-006)', (
      tester,
    ) async {
      setSurface(tester, const Size(1280, 900));
      final services = await demoServices(advancedSettings: true);
      await tester.pumpWidget(testApp(services, section: Section.settings));
      await settle(tester);
      expect(_fake(services).sshRsaAllowed, isTrue);
      final tile = find.byKey(const ValueKey('settings-ssh-rsa-keys'));
      await tester.ensureVisible(tile);
      await settle(tester, 4);
      expect(find.text(en.settingsSshRsaKeysSubtitle), findsOneWidget);
      await tester.tap(
        find.descendant(of: tile, matching: find.byType(Switch)),
      );
      await settle(tester, 4);
      expect(_fake(services).sshRsaAllowed, isFalse);
      expect(services.sshRsaKeys.value, isFalse);
      expect(await services.preferences.read(Preferences.sshRsaKeys), 'false');
    });

    testWidgets('FTP form: FTPS address and certificate pin (NET-006)', (
      tester,
    ) async {
      final services = await _openAdd(tester);
      await pickSourceKind(tester, SourceType.ftp);
      expect(find.text(en.sourcesFormFtpUrlHelper), findsOneWidget);
      await _enter(tester, 'source-url', 'ftpes://nas.local/video');
      await _enter(tester, 'source-user', 'anna');
      await _enter(tester, 'source-password', 'pw');
      await _tapText(tester, en.sourcesFormAdvanced);
      await _enter(tester, 'source-tls-pin', 'a' * 64);
      await _submit(tester);
      final d = _fake(services).drafts.first;
      expect(d.type, SourceType.ftp);
      expect(d.address, 'ftpes://nas.local/video');
      expect(d.tlsPin, 'sha256:${'a' * 64}');
      expect(d.sshPrivateKey, isNull);
      expect(d.sshHostKey, isNull);
      await settle(tester, 4);
    });

    testWidgets('NFS form: a user number, no password (NET-005)', (
      tester,
    ) async {
      final services = await _openAdd(tester);
      await pickSourceKind(tester, SourceType.nfs);
      expect(find.text(en.sourcesFormNfsUrlHelper), findsOneWidget);
      expect(find.byKey(const ValueKey('source-password')), findsNothing);
      expect(find.byKey(const ValueKey('source-advanced')), findsNothing);
      await _enter(tester, 'source-url', 'nas.local:/volume1/Video');
      await _enter(tester, 'source-user', 'anna');
      await _submit(tester);
      expect(find.text(en.sourcesFormErrorNfsUser), findsOneWidget);
      expect(_fake(services).drafts, isEmpty);
      await _enter(tester, 'source-user', '1000:100');
      await _submit(tester);
      final d = _fake(services).drafts.first;
      expect(d.type, SourceType.nfs);
      expect(d.address, 'nfs://nas.local/volume1/Video');
      expect(d.username, '1000:100');
      expect(d.password, isNull);
      await settle(tester, 4);
    });

    testWidgets('auto-scan can be switched off in the form', (tester) async {
      final services = await _openAdd(tester);
      await pickSourceKind(tester, SourceType.webdav);
      await _enter(tester, 'source-url', 'nas.local/dav/media');
      await openSourceOptions(tester);
      expect(find.text(en.sourcesFormAutoScan), findsOneWidget);
      final toggle = find.byKey(const ValueKey('source-auto-scan'));
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await tester.pump();
      await _submit(tester);
      final d = _fake(services).drafts.first;
      expect(d.autoScan, isFalse);
      expect(
        services.managedSource(services.sources.last.id)!.autoScan,
        isFalse,
      );
      await settle(tester, 4);
    });

    testWidgets('SMB sync with the password is on and can be turned off', (
      tester,
    ) async {
      // SYNC-010: on with the password (owner, 2026-12-16); "Include the
      // password" only under it.
      final services = await _openAdd(tester);
      await pickSourceKind(tester, SourceType.smb);
      await _enter(tester, 'source-host', 'nas.local');
      await _enter(tester, 'source-share', 'media');
      await _enter(tester, 'source-user', 'viewer');
      await _enter(tester, 'source-password', 's3cret');
      // Closed, the row still says that the password goes along (DSN-054).
      expect(find.textContaining(en.sourcesOptionSync), findsOneWidget);
      await openSourceOptions(tester);
      final withPassword = find.byKey(const ValueKey('source-sync-password'));
      expect(tester.widget<FormSwitch>(withPassword).value, isTrue);
      final sync = find.byKey(const ValueKey('source-sync'));
      await tester.ensureVisible(sync);
      await tester.tap(sync);
      await tester.pump();
      expect(withPassword, findsNothing);
      await tester.tap(sync);
      await tester.pump();
      expect(tester.widget<FormSwitch>(withPassword).value, isTrue);
      expect(find.text(en.sourcesFormSyncPasswordHint), findsOneWidget);
      await tester.ensureVisible(withPassword);
      await settle(tester, 4);
      await capture(tester, 'sync-010/01-smb-form-sync-desktop');
      await _submit(tester);
      final d = _fake(services).drafts.last;
      expect(d.sync, SourceSyncMode.password);
      final smb = services.sources.firstWhere((s) => s.kind == SourceKind.smb);
      expect(services.managedSource(smb.id)!.sync, SourceSyncMode.password);
      await settle(tester, 4);
      await _openSourcesScreen(tester);
      await openSourceMenu(tester, smb.id);
      await tester.tap(find.byKey(const ValueKey('source-menu-details')));
      await settle(tester, 6);
      expect(find.text(en.sourcesSyncedWithPassword), findsOneWidget);
      await capture(tester, 'sync-010/02-sources-synced-desktop');
    });

    testWidgets('local folders have no sync switch', (tester) async {
      await _openAdd(tester);
      await pickSourceKind(tester, SourceType.local);
      expect(find.byKey(const ValueKey('source-sync')), findsNothing);
    });

    testWidgets('a core error is shown as a readable sentence', (tester) async {
      final services = await _openAdd(tester);
      _fake(services).nextError = SourceException.fromCore(
        'unreachable',
        'source 9: authentication failed: STATUS_LOGON_FAILURE',
      );
      await pickSourceKind(tester, SourceType.smb);
      await _enter(tester, 'source-host', 'nas');
      await _enter(tester, 'source-share', 'media');
      await _submit(tester);
      expect(find.text(en.sourcesErrorAuth), findsOneWidget);
      expect(find.text(en.sourcesErrorDetails), findsOneWidget);
      // The dialog stays open for a fix.
      expect(find.byKey(const ValueKey('source-submit')), findsOneWidget);
    });

    testWidgets('simplified mode: only local folders', (tester) async {
      await _openAdd(tester, reduced: true);
      // Everything but a local folder needs the Rust core: not offered, and
      // no heading over nothing.
      expect(find.byKey(const ValueKey('source-place-local')), findsOneWidget);
      for (final p in ['network', 'server', 'cloud', 'playlist']) {
        expect(find.byKey(ValueKey('source-place-$p')), findsNothing);
      }
      await pickSourceKind(tester, SourceType.local);
      expect(find.byKey(const ValueKey('source-folder')), findsOneWidget);
    });
  });

  group('Sources screen', () {
    testWidgets('status, last scan, readable error, rescan', (tester) async {
      setSurface(tester, const Size(1280, 900));
      final services = await demoServices();
      await tester.pumpWidget(testApp(services, section: Section.settings));
      await settle(tester);
      await _openSourcesScreen(tester);
      expect(find.text(en.sourcesTitle), findsOneWidget);
      expect(find.text('Demo library'), findsOneWidget);
      expect(find.textContaining(en.sourcesStatusHere), findsOneWidget);
      // What is in it, in place of dates and addresses (DSN-054).
      expect(find.textContaining(en.sourcesHoldsFilms(14)), findsOneWidget);

      await openSourceMenu(tester);
      await tester.tap(find.text(en.sourcesRescan));
      await settle(tester, 20);
      expect(services.scanProgress?.isDone, isTrue);
      // What the scan brought is in the row, when it was in the details.
      expect(find.textContaining(en.sourcesStatusHere), findsOneWidget);
      await openSourceMenu(tester);
      await tester.tap(find.byKey(const ValueKey('source-menu-details')));
      await settle(tester, 6);
      expect(find.text(en.sourcesAgoJustNow), findsOneWidget);
      await tester.tap(find.text(en.sourcesClose));
      await settle(tester, 6);

      _fake(services).nextError = const SourceException(
        SourceErrorCode.timedOut,
        'timed out: no answer from nas',
      );
      await openSourceMenu(tester);
      await tester.tap(find.text(en.sourcesCheck));
      await settle(tester, 6);
      expect(find.textContaining(en.sourcesStatusOffline), findsOneWidget);
      expect(find.text(en.sourcesErrorTimedOut), findsOneWidget);
    });

    testWidgets('a check says the name in the language of the app (BUG-484)', (
      tester,
    ) async {
      setSurface(tester, const Size(1280, 900));
      final services = await demoServices();
      final uk = lookupAppLocalizations(const Locale('uk'));
      final m = services.managedSource('src-demo')!;
      await services.updateSource(
        m.id,
        SourceDraft(
          type: m.type,
          name: uk.filesStorageDevice,
          address: m.address,
        ),
      );
      await tester.pumpWidget(testApp(services, section: Section.settings));
      await settle(tester);
      await _openSourcesScreen(tester);
      await openSourceMenu(tester);
      await tester.tap(find.text(en.sourcesCheck));
      await settle(tester, 6);
      expect(
        find.text(en.sourcesCheckOk(en.filesStorageDevice)),
        findsOneWidget,
      );
      expect(find.textContaining(uk.filesStorageDevice), findsNothing);
    });

    testWidgets('speed test shows the speed in plain words', (tester) async {
      setSurface(tester, const Size(1280, 900));
      final services = await demoServices();
      await tester.pumpWidget(testApp(services, section: Section.settings));
      await settle(tester);
      await _openSourcesScreen(tester);
      await openSourceMenu(tester);
      await tester.tap(find.text(en.sourcesSpeedTest));
      await settle(tester, 6);
      expect(find.byType(SpeedTestDialog), findsOneWidget);
      expect(find.text(en.sourcesSpeedRead('32.0 MB/s')), findsOneWidget);
      expect(
        find.text(en.sourcesSpeedResponse(en.sourcesLatencyMs(4))),
        findsOneWidget,
      );
      await tester.tap(find.text(en.sourcesClose));
      await settle(tester, 4);
      await openSourceMenu(tester);
      await tester.tap(find.byKey(const ValueKey('source-menu-details')));
      await settle(tester, 6);
      expect(
        find.text(en.sourcesSpeedLine('32.0 MB/s', en.sourcesLatencyMs(4))),
        findsOneWidget,
      );
    });

    testWidgets('edit keeps the password unless it is replaced', (
      tester,
    ) async {
      setSurface(tester, const Size(1280, 900));
      final services = await demoServices(empty: true);
      final nas = await services.createSource(
        const SourceDraft(
          type: SourceType.smb,
          name: 'NAS',
          address: 'smb://nas/media',
          username: 'anna',
          password: 'old-pass',
        ),
      );
      // Started without sources: past the first-run setup (UI-004).
      await services.completeOnboarding();
      await tester.pumpWidget(testApp(services, section: Section.settings));
      await settle(tester);
      await _openSourcesScreen(tester);
      await openSourceMenu(tester);
      await tester.tap(find.text(en.sourcesEdit));
      await settle(tester, 4);
      expect(find.text(en.sourcesEditTitle), findsOneWidget);
      expect(find.text(en.sourcesFormPasswordKeep), findsOneWidget);
      await _enter(tester, 'source-name', 'Home NAS');
      await _submit(tester);
      final d = _fake(services).drafts.last;
      expect(d.name, 'Home NAS');
      expect(d.address, 'smb://nas/media');
      expect(d.password, isNull); // keep
      expect(services.managedSource(nas.id)!.hasPassword, isTrue);
      expect(await services.secureStore.read('smb_password_${nas.id}'), isNull);
      expect(find.text('Home NAS'), findsWidgets);
    });

    testWidgets('a mistyped password does not replace the good one', (
      tester,
    ) async {
      setSurface(tester, const Size(1280, 900));
      final services = await demoServices(empty: true);
      final nas = await services.createSource(
        const SourceDraft(
          type: SourceType.webdav,
          name: 'NAS',
          address: 'https://nas/media',
          username: 'anna',
          password: 'old-pass',
        ),
      );
      await services.completeOnboarding();
      await tester.pumpWidget(testApp(services, section: Section.settings));
      await settle(tester);
      unawaited(
        showEditSourceDialog(
          tester.element(find.byType(AppShell)),
          services.managedSource(nas.id)!,
        ),
      );
      await settle(tester, 8);
      final fake = _fake(services);
      final saved = fake.drafts.length;
      fake.checkError = const SourceException(
        SourceErrorCode.authFailed,
        'the server rejected the password',
      );
      await _enter(tester, 'source-password', 'mistyped');
      await _submit(tester);
      final wrong = sourceErrorText(en, SourceErrorCode.authFailed);
      expect(find.text(wrong), findsOneWidget);
      expect(fake.drafts, hasLength(saved));
      // Another answer: what was wrong with the old one goes.
      final forget = find.text(en.sourcesFormForgetPassword);
      await tester.ensureVisible(forget);
      await tester.tap(forget);
      await settle(tester);
      expect(find.text(wrong), findsNothing);
      await tester.tap(forget);
      await settle(tester);

      fake.checkError = null;
      await _submit(tester);
      expect(fake.drafts, hasLength(saved + 1));
      expect(fake.drafts.last.password, 'mistyped');

      // A new name of a server that is off now is saved all the same.
      fake.checkError = const SourceException(SourceErrorCode.unreachable);
      await services.updateSource(
        nas.id,
        draftOf(services.managedSource(nas.id)!, name: 'Attic'),
        check: true,
      );
      expect(services.managedSource(nas.id)!.name, 'Attic');
    });

    testWidgets('remove asks first and drops the source', (tester) async {
      setSurface(tester, const Size(1280, 900));
      final services = await demoServices();
      await services.createSource(
        const SourceDraft(
          type: SourceType.local,
          name: 'Cartoons',
          address: '/srv/cartoons',
        ),
      );
      await tester.pumpWidget(testApp(services, section: Section.settings));
      await settle(tester);
      await _openSourcesScreen(tester);
      expect(find.text('Demo library'), findsOneWidget);
      await openSourceMenu(tester);
      await tester.tap(find.text(en.settingsRemove).first);
      await settle(tester, 4);
      expect(find.text(en.settingsRemoveSourceTitle), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('long-press-menu-confirm-ok')),
      );
      await settle(tester, 6);
      expect(services.sources.map((s) => s.name), ['Cartoons']);
      expect(services.managedSources.map((s) => s.name), ['Cartoons']);
      expect(find.text('Demo library'), findsNothing);
      expect(find.text('Cartoons'), findsOneWidget);
    });

    // BUG-234: the dialog of a network source says that its downloads go,
    // and the core is asked to delete them.
    testWidgets('a removed source takes its downloads along', (tester) async {
      setSurface(tester, const Size(1280, 900));
      final backend = FakeOfflineBackend()..addCopy('m1', 'Dune', 1 << 20);
      final offline = OfflineController(backend);
      final services = await demoServices(offline: offline);
      await offline.refresh();
      final nas = await services.createSource(
        const SourceDraft(
          type: SourceType.smb,
          name: 'NAS',
          address: 'smb://nas/media/Films #1',
        ),
      );
      backend.leftBySource = {'m1'};
      await tester.pumpWidget(testApp(services, section: Section.settings));
      await settle(tester);
      await _openSourcesScreen(tester);
      await openSourceMenu(tester, nas.id);
      await tester.tap(find.text(en.settingsRemove).first);
      await settle(tester, 4);
      expect(find.textContaining(en.sourcesRemoveDownloads), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('long-press-menu-confirm-ok')),
      );
      await settle(tester, 6);
      expect(services.managedSource(nas.id), isNull);
      expect(offline.downloads, isEmpty);
    });

    // BUG-234: another device removed the source; its row is already gone.
    testWidgets('a source removed by sync takes its downloads along', (
      tester,
    ) async {
      final backend = FakeOfflineBackend()..addCopy('m1', 'Dune', 1 << 20);
      final offline = OfflineController(backend);
      final sync = FakeDeviceSync(id: 'pc', name: 'PC');
      final services = await demoServices(offline: offline, sync: sync);
      await offline.refresh();
      final nas = await services.createSource(
        const SourceDraft(
          type: SourceType.smb,
          name: 'NAS',
          address: 'smb://nas/media',
        ),
      );
      backend.leftBySource = {'m1'};
      // A change that removes no source does not look for left copies.
      sync.remoteChange();
      await settle(tester, 6);
      expect(offline.downloads, hasLength(1));
      await services.sourceManager.delete(nas.id);
      await services.library.removeSource(nas.id);
      sync.remoteChange();
      await settle(tester, 6);
      expect(services.managedSource(nas.id), isNull);
      expect(offline.downloads, isEmpty);
    });

    testWidgets('simplified mode banner and no speed test or edit', (
      tester,
    ) async {
      setSurface(tester, const Size(1280, 900));
      final services = await demoServices(reducedSources: true);
      final gone = Directory.systemTemp.createTempSync('kinolune_gone_');
      gone.deleteSync();
      final usb = await services.createSource(
        SourceDraft(type: SourceType.local, name: 'USB', address: gone.path),
      );
      await tester.pumpWidget(testApp(services, section: Section.settings));
      await settle(tester);
      await _openSourcesScreen(tester);
      expect(find.text(en.sourcesReducedBanner('Kinolune')), findsOneWidget);
      await openSourceMenu(tester, usb.id);
      expect(find.text(en.sourcesSpeedTest), findsNothing);
      expect(find.text(en.sourcesEdit), findsNothing);
      expect(find.text(en.sourcesRescan), findsOneWidget);
      await tester.tapAt(const Offset(4, 4));
      await settle(tester, 8);
      // The USB folder is gone: offline with a readable reason.
      Finder inCard(String text) => find.descendant(
        of: find.byKey(ValueKey('source-card-${usb.id}')),
        matching: find.textContaining(text),
      );
      expect(inCard(en.sourcesStatusOffline), findsOneWidget);
      expect(inCard(en.sourcesErrorPathNotFound), findsOneWidget);
    });
  });
}
