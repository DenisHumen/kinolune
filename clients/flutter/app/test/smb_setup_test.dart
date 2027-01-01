// SPDX-License-Identifier: MPL-2.0
//
// UI-028: adding an SMB folder step by step (server, sign in, pick the
// folder), finding a typed path, plain errors, "Choose folder" in the edit
// form and on a broken source; phone, desktop and TV with the remote.
// With KINOLUNE_SCREENSHOTS_DIR set the frames are written there:
//   KINOLUNE_SCREENSHOTS_DIR=$PWD/../../../docs/screenshots/progress \
//     flutter test test/smb_setup_test.dart

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_smb_server.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/discovery.dart';
import 'package:kinolune/sources/source_address.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/widgets/form_window.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

final en = lookupAppLocalizations(const Locale('en'));
final ru = lookupAppLocalizations(const Locale('ru'));

FakeSourceManager _fake(AppServices s) => s.sourceManager as FakeSourceManager;

const _nas = StaticSourceDiscovery([
  DiscoveredSource(
    type: SourceType.smb,
    name: 'Home NAS',
    host: 'nas.local',
    url: 'smb://192.168.1.10/',
  ),
]);

/// Discovery whose sockets were refused (no network, firewall).
class _BrokenDiscovery implements SourceDiscovery {
  const _BrokenDiscovery();

  @override
  bool get supported => true;

  @override
  Stream<List<DiscoveredSource>> watch() =>
      Stream.error(StateError('mDNS sockets refused'));

  @override
  Stream<List<DiscoveredServer>> watchServers() => const Stream.empty();
}

/// Discovery that finds nothing (a firewall that drops the answers).
class _SilentDiscovery implements SourceDiscovery {
  const _SilentDiscovery();

  @override
  bool get supported => true;

  @override
  Stream<List<DiscoveredSource>> watch() => Stream.value(const []);

  @override
  Stream<List<DiscoveredServer>> watchServers() => const Stream.empty();
}

Future<AppServices> _open(
  WidgetTester t, {
  Size size = const Size(1280, 900),
  FormFactor formFactor = FormFactor.desktop,
  SourceDiscovery discovery = const NoSourceDiscovery(),
  Locale? locale,
  double dpr = 1,
}) async {
  setSurface(t, size, dpr: dpr);
  final services = await demoServices(discovery: discovery);
  if (locale != null) services.locale.value = locale;
  await t.pumpWidget(
    testApp(services, formFactor: formFactor, section: Section.settings),
  );
  await settle(t);
  return services;
}

Future<void> _tapKey(WidgetTester t, String key) async {
  final f = find.byKey(ValueKey(key));
  await t.ensureVisible(f);
  await t.pump();
  await t.tap(f);
  await settle(t, 6);
}

Future<void> _enter(WidgetTester t, String key, String text) async {
  final f = find.byKey(ValueKey(key));
  await t.ensureVisible(f);
  await t.enterText(f, text);
  await t.pump();
}

Future<void> _startSmb(WidgetTester t, AppLocalizations l) async {
  // DSN-029: in the «library» group of Settings.
  await openSettingsGroup(t, 'library');
  await t.ensureVisible(find.text(l.addSourceTitle).first);
  await t.tap(find.text(l.addSourceTitle).first);
  await settle(t, 6);
  await pickSourceKind(t, SourceType.smb);
  await settle(t, 6);
}

Future<void> _signIn(WidgetTester t, {String password = 'secret'}) async {
  await _enter(t, 'smb-user', 'alex');
  await _enter(t, 'smb-password', password);
  await _tapKey(t, 'smb-connect');
}

/// Whether the focused widget is [finder] or inside it.
bool _focused(Finder finder) {
  final ctx = FocusManager.instance.primaryFocus?.context;
  if (ctx == null) return false;
  return find
      .descendant(
        of: finder,
        matching: find.byElementPredicate((e) => e == ctx),
      )
      .evaluate()
      .isNotEmpty;
}

/// Opens the Sources screen, then marks source [id] broken the way the core
/// reports a wrong share ("Check connection").
Future<void> _sourcesWithBroken(
  WidgetTester t,
  AppServices services,
  AppLocalizations l,
  String id,
) async {
  await t.ensureVisible(find.text(l.sourcesManage));
  await t.tap(find.text(l.sourcesManage));
  await settle(t, 8);
  _fake(services).nextError = const SourceException(
    SourceErrorCode.shareNotFound,
    'source 1: not found: smb://192.168.1.10/home: share not found: '
    'Connect failed: Tree Connect failed (NT status 0xC00000CC)',
  );
  await services.checkSource(id);
  await settle(t, 4);
  await t.scrollUntilVisible(
    find.byKey(ValueKey('source-card-$id')),
    300,
    scrollable: pageScrollables().first,
  );
  await settle(t, 2);
}

void main() {
  setUpAll(loadAppFonts);

  group('what the user pastes', () {
    test('any server text is taken apart', () {
      final cases = <String, (String, String, String?)>{
        '192.168.1.23': ('192.168.1.23', '', null),
        r'\\nas\Media\Movies': ('nas', 'Media/Movies', null),
        'smb://nas:445/Media/': ('nas:445', 'Media', null),
        'nas/home/alex/films': ('nas', 'home/alex/films', null),
        '//nas/share': ('nas', 'share', null),
        'alex@nas/x': ('nas', 'x', 'alex'),
        'alex:pw@nas': ('nas', '', 'alex'),
        '/home/alex/smb_shared/torrents/downloads': (
          '',
          'home/alex/smb_shared/torrents/downloads',
          null,
        ),
        ' "smb://nas/a b" ': ('nas', 'a b', null),
      };
      for (final MapEntry(:key, value: (host, path, user)) in cases.entries) {
        final p = parseSmbInput(key);
        expect((p.host, p.path, p.user), (host, path, user), reason: key);
      }
      final p = parseSmbInput('nas/home/alex/films');
      expect((p.share, p.folder), ('home', 'alex/films'));
    });

    test('a wrong share name is not a moved folder', () {
      expect(
        classifySourceMessage(
          'source 3: not found: smb://192.168.1.23/home: share not found: '
          'Connect failed: Tree Connect failed (NT status 0xC00000CC)',
        ),
        SourceErrorCode.shareNotFound,
      );
      expect(
        classifySourceMessage('source 3: not found: smb://nas/media/Movies'),
        SourceErrorCode.pathNotFound,
      );
    });
  });

  group('add flow', () {
    testWidgets('the owner\'s typed path is found and saved', (t) async {
      final services = await _open(t);
      await _startSmb(t, en);
      expect(find.text(en.sourcesSmbSetupStep(1, 3)), findsOneWidget);
      await _enter(t, 'smb-server', '192.168.1.10');
      // What was typed in alpha.7: a path as on the server's disk.
      await _enter(t, 'smb-path', 'home/alex/smb_shared/torrents/downloads');
      await _tapKey(t, 'smb-next');
      expect(
        find.text(en.sourcesSmbSetupLoginHeading('192.168.1.10')),
        findsOne,
      );
      await _signIn(t);
      expect(
        find.text(
          en.sourcesSmbSetupFoundOne('smb_shared', 'torrents/downloads'),
        ),
        findsOneWidget,
      );
      expect(
        find.text('192.168.1.10 › smb_shared › torrents › downloads'),
        findsOneWidget,
      );
      expect(find.text(en.sourcesSmbSetupFiles(2)), findsOneWidget);
      await _tapKey(t, 'smb-use-folder');

      final d = _fake(services).drafts.single;
      expect(d.type, SourceType.smb);
      expect(d.address, 'smb://192.168.1.10/smb_shared/torrents/downloads');
      expect(d.name, 'downloads');
      expect(d.username, 'alex');
      expect(d.password, 'secret');
      expect(d.sync, SourceSyncMode.password, reason: 'BUG-793');
      expect(find.byKey(const ValueKey('smb-browser')), findsNothing);
    });

    testWidgets('a pasted full address works the same', (t) async {
      final services = await _open(t);
      await _startSmb(t, en);
      await _enter(t, 'smb-server', r'\\192.168.1.10\home\alex\Documents');
      await _tapKey(t, 'smb-next');
      await _signIn(t);
      expect(
        find.text(en.sourcesSmbSetupFoundOne('alex', 'Documents')),
        findsOne,
      );
      await _tapKey(t, 'smb-use-folder');
      expect(
        _fake(services).drafts.single.address,
        'smb://192.168.1.10/alex/Documents',
      );
    });

    testWidgets('a folder that is there already: said, and another one is a '
        'tap away (BUG-510)', (t) async {
      final services = await _open(t, discovery: _nas);
      await services.createSource(
        const SourceDraft(
          type: SourceType.smb,
          name: 'Films',
          address: 'smb://192.168.1.10/Media/Movies',
          username: 'alex',
        ),
      );
      await _startSmb(t, en);
      await _tapKey(t, 'smb-server-192.168.1.10');
      await _signIn(t);
      await _tapKey(t, 'smb-share-Media');
      await _tapKey(t, 'smb-use-folder');
      expect(find.text(en.sourcesErrorHoldsAdded), findsOneWidget);
      expect(find.byKey(const ValueKey('smb-folder-Movies')), findsOneWidget);
      await _tapKey(t, 'smb-folder-Movies');
      expect(find.text(en.sourcesErrorHoldsAdded), findsNothing);
      await _tapKey(t, 'smb-use-folder');
      expect(find.text(en.sourcesErrorAlreadyAdded), findsOneWidget);
      expect(find.text(en.sourcesSmbSetupRetry), findsNothing);
      expect(_fake(services).drafts, hasLength(1));
    });

    testWidgets('pick a folder without knowing any names', (t) async {
      final services = await _open(t, discovery: _nas);
      await _startSmb(t, en);
      // The server found on the network: one tap.
      await _tapKey(t, 'smb-server-192.168.1.10');
      await _signIn(t);
      // Shared folders of the server, nothing hidden or technical.
      for (final s in ['Media', 'smb_shared', 'public']) {
        expect(find.byKey(ValueKey('smb-share-$s')), findsOneWidget);
      }
      // Among the shared folders there is nothing to take yet.
      expect(find.byKey(const ValueKey('smb-use-folder')), findsNothing);
      await _tapKey(t, 'smb-share-Media');
      // BUG-179: not the app's own folders.
      expect(find.textContaining('.kinolune'), findsNothing);
      await _tapKey(t, 'smb-folder-Movies');
      expect(find.text('Home NAS › Media › Movies'), findsOneWidget);
      await _tapKey(t, 'smb-up');
      expect(find.text('Home NAS › Media'), findsOneWidget);
      await _tapKey(t, 'smb-folder-Movies');
      await _tapKey(t, 'smb-use-folder');
      expect(
        _fake(services).drafts.single.address,
        'smb://192.168.1.10/Media/Movies',
      );
    });

    testWidgets('a discovered server in the kind list skips step 1', (t) async {
      await _open(t, discovery: _nas);
      await t.ensureVisible(find.text(en.addSourceTitle).first);
      await t.tap(find.text(en.addSourceTitle).first);
      await settle(t, 6);
      await t.tap(find.text('Home NAS'));
      await settle(t, 6);
      expect(find.text(en.sourcesSmbSetupStep(2, 3)), findsOneWidget);
      // BUG-301: by the name it was found, not by its address.
      expect(find.text(en.sourcesSmbSetupLoginHeading('Home NAS')), findsOne);
      await _tapKey(t, 'smb-guest');
      await _tapKey(t, 'smb-connect');
      await _tapKey(t, 'smb-share-public');
      expect(find.text('Home NAS › public'), findsOneWidget);
    });

    testWidgets('guest sees the open folders only', (t) async {
      final services = await _open(t);
      await _startSmb(t, en);
      await _enter(t, 'smb-server', '192.168.1.10');
      await _tapKey(t, 'smb-next');
      await _tapKey(t, 'smb-guest');
      expect(find.byKey(const ValueKey('smb-user')), findsNothing);
      await _tapKey(t, 'smb-connect');
      expect(find.byKey(const ValueKey('smb-share-public')), findsOneWidget);
      expect(find.byKey(const ValueKey('smb-share-Media')), findsNothing);
      await _tapKey(t, 'smb-share-public');
      await _tapKey(t, 'smb-use-folder');
      final d = _fake(services).drafts.single;
      expect(d.address, 'smb://192.168.1.10/public');
      expect(d.username, isNull);
      expect(d.password, isNull);
      expect(d.sync, SourceSyncMode.password, reason: 'BUG-793');
    });

    testWidgets('errors say what to do', (t) async {
      final services = await _open(t);
      await _startSmb(t, en);
      await _tapKey(t, 'smb-next');
      expect(find.text(en.sourcesSmbSetupServerEmpty), findsOneWidget);
      await _enter(t, 'smb-server', '192.168.1.99');
      await _tapKey(t, 'smb-next');
      await _signIn(t);
      expect(find.text(en.sourcesSmbErrorUnreachable), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('form-back')));
      await settle(t, 4);
      await _enter(t, 'smb-server', '192.168.1.10');
      await _tapKey(t, 'smb-next');
      await _signIn(t, password: 'wrong');
      expect(find.text(en.sourcesSmbErrorAuth), findsOneWidget);
      expect(find.text(en.sourcesErrorPathNotFound), findsNothing);
      // Still on the sign-in step, ready for another try: the next password
      // is typed over this one.
      final password = t
          .widget<TextField>(find.byKey(const ValueKey('smb-password')))
          .controller!;
      expect(password.selection.textInside(password.text), 'wrong');
      await _signIn(t);
      expect(find.byKey(const ValueKey('smb-share-Media')), findsOneWidget);
      // A guest refused by a server that wants a password.
      _fake(services).smbServers = [
        FakeSmbServer(address: '192.168.1.10', guestShares: const {}),
      ];
      await t.tap(find.byKey(const ValueKey('form-back')));
      await settle(t, 4);
      await _tapKey(t, 'smb-guest');
      _fake(services).nextError = const SourceException(
        SourceErrorCode.permissionDenied,
        'permission denied: smb://192.168.1.10/IPC\$',
      );
      await _tapKey(t, 'smb-connect');
      expect(find.text(en.sourcesSmbErrorGuestRefused), findsOneWidget);
    });

    testWidgets('a path that is nowhere: pick from the list', (t) async {
      await _open(t);
      await _startSmb(t, en);
      await _enter(t, 'smb-server', '192.168.1.10/home/alex/nope');
      await _tapKey(t, 'smb-next');
      await _signIn(t);
      expect(
        find.text(en.sourcesSmbSetupNotFound('home/alex/nope')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('smb-share-Media')), findsOneWidget);
    });

    testWidgets('several places fit: the user picks one', (t) async {
      final services = await _open(t);
      _fake(services).smbServers = [
        FakeSmbServer(
          address: 'nas',
          shares: const {
            'Media': ['Movies/a.mkv'],
            'Movies': ['b.mkv'],
          },
        ),
      ];
      await _startSmb(t, en);
      await _enter(t, 'smb-server', 'nas/Media/Movies');
      await _tapKey(t, 'smb-next');
      await _signIn(t);
      expect(find.text(en.sourcesSmbSetupFoundMany), findsOneWidget);
      await _tapKey(t, 'smb-candidate-Movies');
      await _tapKey(t, 'smb-use-folder');
      expect(_fake(services).drafts.single.address, 'smb://nas/Movies');
    });

    testWidgets('saving errors show and the button works again', (t) async {
      final services = await _open(t);
      await _startSmb(t, en);
      await _enter(t, 'smb-server', '192.168.1.10');
      await _tapKey(t, 'smb-next');
      await _signIn(t);
      await _tapKey(t, 'smb-share-Media');
      // The keychain did not answer while saving the password.
      _fake(services).nextError = SourceException.fromCore(
        'secrets',
        'secret store: secret storage did not answer: '
            'secret-service set took longer than 10 s',
      );
      await _tapKey(t, 'smb-use-folder');
      expect(find.text(en.sourcesErrorSecretTimeout), findsOneWidget);
      final use = t.widget<FormAction>(
        find.byKey(const ValueKey('smb-use-folder')),
      );
      expect(use.onPressed, isNotNull);
      await _tapKey(t, 'smb-use-folder');
      expect(_fake(services).drafts.last.address, 'smb://192.168.1.10/Media');
    });

    testWidgets('advanced options stay folded and are used', (t) async {
      final services = await _open(t);
      await _startSmb(t, en);
      await _enter(t, 'smb-server', '192.168.1.10');
      await _tapKey(t, 'smb-next');
      expect(find.byKey(const ValueKey('source-domain')), findsNothing);
      await _tapKey(t, 'smb-advanced');
      await _enter(t, 'source-domain', 'HOME');
      await t.tap(find.text(en.sourcesFormSmbVersionSmb3));
      await settle(t, 2);
      await _signIn(t);
      final login = _fake(services).smbLogins.last;
      expect(login.smb.domain, 'HOME');
      expect(login.smb.version, 'smb3');
      expect(login.toString(), isNot(contains('secret')));
    });
  });

  // UI-031: the owner's Samba lets the user in but hides its share list;
  // no `[homes]`, the films are in a share named `shared`.
  group('a server that hides its shared folders', () {
    FakeSmbServer hiding(Map<String, List<String>> shares) => FakeSmbServer(
      address: '192.168.1.10',
      shares: shares,
      homeShares: false,
      hidesShareList: true,
    );
    const owners = {
      'shared': ['torrents/downloads/Dune (2021).mkv'],
    };

    testWidgets('no share name to guess: the user types it', (t) async {
      final services = await _open(t);
      _fake(services).smbServers = [
        hiding({
          'kino': ['films/a.mkv'],
        }),
      ];
      await _startSmb(t, en);
      await _enter(t, 'smb-server', '192.168.1.10');
      await _tapKey(t, 'smb-next');
      await _signIn(t);
      // Step 3, not "the server does not answer".
      expect(find.text(en.sourcesSmbSetupStep(3, 3)), findsOneWidget);
      expect(find.text(en.sourcesSmbErrorUnreachable), findsNothing);
      expect(find.text(en.sourcesSmbSetupSharesHidden), findsOneWidget);
      expect(find.text(en.sourcesSmbSetupNoShares), findsNothing);
      expect(find.text(en.sourcesSmbSetupShareNameHint), findsOneWidget);
      expect(_focused(find.byKey(const ValueKey('smb-share-name'))), isTrue);
      // A wrong name says so and keeps the field.
      await _enter(t, 'smb-share-name', 'films');
      await _tapKey(t, 'smb-share-open');
      expect(find.text(en.sourcesSmbSetupShareNameMissing('films')), findsOne);
      expect(find.byKey(const ValueKey('smb-share-name')), findsOneWidget);
      expect(find.text(en.sourcesSmbSetupSharesHidden), findsOneWidget);
      // The right one opens like any share; Enter works too.
      await _enter(t, 'smb-share-name', 'kino');
      await t.testTextInput.receiveAction(TextInputAction.go);
      await settle(t, 6);
      expect(find.text('192.168.1.10 › kino'), findsOneWidget);
      await _tapKey(t, 'smb-folder-films');
      await _tapKey(t, 'smb-use-folder');
      final d = _fake(services).drafts.single;
      expect(d.address, 'smb://192.168.1.10/kino/films');
      expect(d.username, 'alex');
    });

    testWidgets('a pasted address in the name field', (t) async {
      final services = await _open(t);
      _fake(services).smbServers = [
        hiding({
          'kino': ['films/a.mkv'],
        }),
      ];
      await _startSmb(t, en);
      await _enter(t, 'smb-server', '192.168.1.10');
      await _tapKey(t, 'smb-next');
      await _signIn(t);
      await _enter(t, 'smb-share-name', r'\\192.168.1.10\kino\films');
      await _tapKey(t, 'smb-share-open');
      expect(find.text('192.168.1.10 › kino › films'), findsOneWidget);
    });

    testWidgets('a usual name is found and offered', (t) async {
      final services = await _open(t);
      _fake(services).smbServers = [hiding(owners)];
      await _startSmb(t, en);
      await _enter(t, 'smb-server', '192.168.1.10');
      await _tapKey(t, 'smb-next');
      await _signIn(t);
      expect(find.text(en.sourcesSmbSetupSharesHiddenFound), findsOneWidget);
      expect(find.text(en.sourcesSmbSetupFoundShare('shared')), findsOneWidget);
      // Typing stays possible next to what was found.
      expect(find.byKey(const ValueKey('smb-share-name')), findsOneWidget);
      await t.tap(find.text(en.sourcesSmbSetupFoundShare('shared')));
      await settle(t, 6);
      await _tapKey(t, 'smb-folder-torrents');
      await _tapKey(t, 'smb-folder-downloads');
      await _tapKey(t, 'smb-use-folder');
      expect(
        _fake(services).drafts.single.address,
        'smb://192.168.1.10/shared/torrents/downloads',
      );
    });

    testWidgets('the disk path the owner knows is found', (t) async {
      final services = await _open(t);
      _fake(services).smbServers = [hiding(owners)];
      await _startSmb(t, en);
      await _enter(t, 'smb-server', '192.168.1.10');
      await _enter(t, 'smb-path', '/home/alex/smb_shared/torrents/downloads');
      await _tapKey(t, 'smb-next');
      await _signIn(t);
      expect(
        find.text(en.sourcesSmbSetupFoundOne('shared', 'torrents/downloads')),
        findsOneWidget,
      );
      await _tapKey(t, 'smb-use-folder');
      expect(
        _fake(services).drafts.single.address,
        'smb://192.168.1.10/shared/torrents/downloads',
      );
    });

    testWidgets('a wrong password is still a wrong password', (t) async {
      final services = await _open(t);
      _fake(services).smbServers = [hiding(owners)];
      await _startSmb(t, en);
      await _enter(t, 'smb-server', '192.168.1.10');
      await _tapKey(t, 'smb-next');
      await _signIn(t, password: 'wrong');
      expect(find.text(en.sourcesSmbErrorAuth), findsOneWidget);
      expect(find.text(en.sourcesSmbSetupStep(2, 3)), findsOneWidget);
      expect(find.byKey(const ValueKey('smb-share-name')), findsNothing);
    });

    testWidgets('the core\'s message is classified', (t) async {
      expect(
        SourceException.fromCore(
          'probe',
          'permission denied: share list refused: smb://nas/: '
              'ShareEnum failed: libsmb2 returned 0 (errno 32)',
        ).code,
        SourceErrorCode.shareListRefused,
      );
    });

    for (final (name, ff, size, dpr) in <(String, FormFactor, Size, double)>[
      ('desktop', FormFactor.desktop, const Size(1280, 800), 1),
      ('phone', FormFactor.phone, const Size(390, 844), 2),
      ('tv', FormFactor.tv, const Size(1920, 1080), 1),
    ]) {
      testWidgets('the name field on $name', (t) async {
        final services = await _open(
          t,
          size: size,
          formFactor: ff,
          locale: const Locale('ru'),
          dpr: dpr,
        );
        _fake(services).smbServers = [
          hiding({
            'kino': ['films/a.mkv'],
          }),
        ];
        await _startSmb(t, ru);
        await _enter(t, 'smb-server', '192.168.1.10');
        await _tapKey(t, 'smb-next');
        await _signIn(t);
        expect(t.takeException(), isNull);
        expect(find.text(ru.sourcesSmbSetupSharesHidden), findsOneWidget);
        await capture(t, 'ui-031/01-type-share-name-$name');
        await _enter(t, 'smb-share-name', 'films');
        await _tapKey(t, 'smb-share-open');
        await capture(t, 'ui-031/02-wrong-share-name-$name');
        await _enter(t, 'smb-share-name', 'kino');
        await _tapKey(t, 'smb-share-open');
        expect(find.byKey(const ValueKey('smb-folder-films')), findsOne);
        expect(t.takeException(), isNull);
        _fake(services).smbServers = [hiding(owners)];
        await t.tap(find.byKey(const ValueKey('form-back')));
        await settle(t, 6);
        await _tapKey(t, 'smb-connect');
        await capture(t, 'ui-031/03-usual-name-found-$name');
      });
    }
  });

  group('fixing an existing source', () {
    Future<(AppServices, ManagedSource)> broken(WidgetTester t) async {
      final services = await _open(t);
      final m = await services.createSource(
        const SourceDraft(
          type: SourceType.smb,
          name: 'Films',
          address: 'smb://192.168.1.10/home/alex/smb_shared/torrents/downloads',
          username: 'alex',
          password: 'secret',
        ),
      );
      _fake(services).drafts.clear();
      return (services, m);
    }

    testWidgets('edit form: "Choose folder" fixes the share', (t) async {
      final (services, m) = await broken(t);
      await _sourcesWithBroken(t, services, en, m.id);
      await openSourceMenu(t, m.id);
      final edit = find.byKey(const ValueKey('source-menu-edit'));
      await t.tap(edit);
      await settle(t, 6);
      expect(
        find.text('home › alex › smb_shared › torrents › downloads'),
        findsOne,
      );
      await _tapKey(t, 'source-choose-folder');
      // Opened right where the folder really is, with the stored password.
      expect(
        find.text(
          en.sourcesSmbSetupFoundOne('smb_shared', 'torrents/downloads'),
        ),
        findsOneWidget,
      );
      expect(_fake(services).smbLogins.last.sourceId, m.id);
      expect(_fake(services).smbLogins.last.password, isNull);
      await _tapKey(t, 'smb-use-folder');
      expect(find.text('smb_shared › torrents › downloads'), findsOneWidget);
      await _tapKey(t, 'source-submit');
      final d = _fake(services).drafts.single;
      expect(d.address, 'smb://192.168.1.10/smb_shared/torrents/downloads');
      expect(d.password, isNull, reason: 'the stored password is kept');
    });

    testWidgets('a broken source offers the fix on its card', (t) async {
      final (services, m) = await broken(t);
      await _sourcesWithBroken(t, services, en, m.id);
      expect(find.text(en.sourcesErrorShareNotFound), findsOneWidget);
      expect(find.text(en.sourcesErrorPathNotFound), findsNothing);
      await _tapKey(t, 'source-fix-folder-${m.id}');
      await _tapKey(t, 'smb-use-folder');
      final d = _fake(services).drafts.single;
      expect(d.address, 'smb://192.168.1.10/smb_shared/torrents/downloads');
      expect(d.username, 'alex');
      expect(d.password, isNull);
      expect(find.text(en.sourcesErrorShareNotFound), findsNothing);
    });
  });

  group('form factors', () {
    testWidgets('phone: every step fits', (t) async {
      final services = await _open(
        t,
        size: const Size(390, 844),
        formFactor: FormFactor.phone,
        locale: const Locale('ru'),
        dpr: 2,
      );
      await _startSmb(t, ru);
      await _enter(t, 'smb-server', '192.168.1.10');
      await _tapKey(t, 'smb-next');
      await _signIn(t);
      await _tapKey(t, 'smb-share-Media');
      await _tapKey(t, 'smb-use-folder');
      expect(t.takeException(), isNull);
      expect(_fake(services).drafts.single.address, 'smb://192.168.1.10/Media');
    });

    testWidgets('TV: the remote stands on the address while searching', (
      t,
    ) async {
      await _open(
        t,
        size: const Size(1920, 1080),
        formFactor: FormFactor.tv,
        discovery: const _SilentDiscovery(),
      );
      await _startSmb(t, en);
      expect(_focused(find.byKey(const ValueKey('smb-server'))), isTrue);
    });

    // A server at home refuses within a frame, one far away takes its time.
    for (final wait in const [Duration.zero, Duration(milliseconds: 300)]) {
      testWidgets('TV: a wrong password leaves its words in sight (BUG-681), '
          '${wait.inMilliseconds} ms', (t) async {
        final services = await _open(
          t,
          size: const Size(1920, 1080),
          formFactor: FormFactor.tv,
          discovery: _nas,
        );
        _fake(services).smbDelay = wait;
        await _startSmb(t, en);
        await t.sendKeyEvent(LogicalKeyboardKey.select);
        await settle(t, 6);
        await _enter(t, 'smb-user', 'alex');
        await _enter(t, 'smb-password', 'wrong');
        // «Done» of the keyboard, not the button.
        await t.testTextInput.receiveAction(TextInputAction.done);
        await settle(t, 6);
        expect(find.text(en.sourcesSmbErrorAuth), findsOneWidget);
        expect(_focused(find.byKey(const ValueKey('smb-connect'))), isTrue);
        expect(t.testTextInput.isVisible, isFalse);
      });
    }

    testWidgets('TV: the remote picks a server and a folder', (t) async {
      final services = await _open(
        t,
        size: const Size(1920, 1080),
        formFactor: FormFactor.tv,
        discovery: _nas,
      );
      await _startSmb(t, en);
      // The found server has the focus: OK opens the sign-in.
      await t.sendKeyEvent(LogicalKeyboardKey.select);
      await settle(t, 6);
      expect(find.text(en.sourcesSmbSetupStep(2, 3)), findsOneWidget);
      // Text comes from the on-screen keyboard or a phone (UI-027).
      await _signIn(t);
      // The first shared folder has the focus; OK opens it.
      expect(_focused(find.byKey(const ValueKey('smb-share-Media'))), isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.select);
      await settle(t, 6);
      expect(find.text('Home NAS › Media'), findsOneWidget);
      // Down to "Use this folder", then OK.
      final use = find.byKey(const ValueKey('smb-use-folder'));
      for (var i = 0; i < 12 && !_focused(use); i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await settle(t, 2);
      }
      expect(_focused(use), isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.select);
      await settle(t, 6);
      expect(_fake(services).drafts.single.address, 'smb://192.168.1.10/Media');
    });
  });

  // UI-029: on Windows alpha.9 "Back" from step 2 turned the dialog into a
  // grey box (release ErrorWidget): step 1 listened to the discovery
  // stream a second time.
  group('back and forth between the steps', () {
    for (final (name, ff, size, dpr) in <(String, FormFactor, Size, double)>[
      ('desktop', FormFactor.desktop, const Size(1280, 800), 1),
      ('phone', FormFactor.phone, const Size(390, 844), 2),
      ('tv', FormFactor.tv, const Size(1920, 1080), 1),
    ]) {
      testWidgets('on $name', (t) async {
        final services = await _open(
          t,
          size: size,
          formFactor: ff,
          discovery: _nas,
          dpr: dpr,
        );
        Future<void> back() async {
          await t.tap(find.byKey(const ValueKey('form-back')));
          await settle(t, 6);
          expect(t.takeException(), isNull);
          expect(find.byType(ErrorWidget), findsNothing);
        }

        await _startSmb(t, en);
        expect(find.byKey(const ValueKey('smb-server-192.168.1.10')), findsOne);
        // 1 → 2 by a typed address, then back: the found list is there again.
        await _enter(t, 'smb-server', '192.168.1.10');
        await _tapKey(t, 'smb-next');
        expect(find.text(en.sourcesSmbSetupStep(2, 3)), findsOneWidget);
        await back();
        expect(find.text(en.sourcesSmbSetupStep(1, 3)), findsOneWidget);
        expect(find.text(en.sourcesSmbSetupServerHeading), findsOneWidget);
        expect(find.byKey(const ValueKey('smb-server-192.168.1.10')), findsOne);
        expect(find.byKey(const ValueKey('smb-path')), findsOneWidget);
        await capture(t, 'ui-029/01-back-to-step-1-$name');
        // 1 → 2 by the found server, 2 → 3, back to 2, 3 again, back to 1.
        await _tapKey(t, 'smb-server-192.168.1.10');
        await _signIn(t);
        expect(find.byKey(const ValueKey('smb-share-Media')), findsOneWidget);
        await back();
        expect(find.text(en.sourcesSmbSetupStep(2, 3)), findsOneWidget);
        expect(find.byKey(const ValueKey('smb-password')), findsOneWidget);
        await _tapKey(t, 'smb-connect');
        expect(find.byKey(const ValueKey('smb-share-Media')), findsOneWidget);
        await back();
        await back();
        expect(find.text(en.sourcesSmbSetupStep(1, 3)), findsOneWidget);
        expect(find.byKey(const ValueKey('smb-server-192.168.1.10')), findsOne);
        // And the flow still ends with a source.
        await _tapKey(t, 'smb-server-192.168.1.10');
        await _tapKey(t, 'smb-connect');
        await _tapKey(t, 'smb-share-Media');
        await _tapKey(t, 'smb-use-folder');
        expect(t.takeException(), isNull);
        expect(
          _fake(services).drafts.single.address,
          'smb://192.168.1.10/Media',
        );
      });
    }

    testWidgets('the error says what libsmb2 said under Details', (t) async {
      await _open(t);
      await _startSmb(t, en);
      await _enter(t, 'smb-server', '192.168.1.99');
      await _tapKey(t, 'smb-next');
      await _signIn(t);
      expect(find.text(en.sourcesSmbErrorUnreachable), findsOneWidget);
      await _tapKey(t, 'smb-error-details');
      expect(find.text('source unavailable: smb://192.168.1.99'), findsOne);
    });
  });

  group('network search', () {
    testWidgets('a failed search says so and how to go on', (t) async {
      await _open(t, discovery: const _BrokenDiscovery());
      await _startSmb(t, en);
      final text = t
          .widget<Text>(
            find.descendant(
              of: find.byKey(const ValueKey('smb-discovery-empty')),
              matching: find.byType(Text),
            ),
          )
          .data!;
      expect(text, contains(en.sourcesSmbSetupDiscoveryFailed));
      expect(text, isNot(contains(en.sourcesSmbSetupSearching)));
      // How to go on is one press away (DSN-054).
      expect(find.text(en.sourcesSmbSetupNotListed), findsNothing);
      await _tapKey(t, 'smb-discovery-help');
      expect(find.text(en.sourcesSmbSetupNotListed), findsOneWidget);
      expect(find.text(en.sourcesSmbSetupWindowsFirewall), findsNothing);
    });

    testWidgets('nobody answers: the ring stops, the advice opens', (t) async {
      await _open(t, discovery: const _SilentDiscovery());
      await _startSmb(t, en);
      expect(find.text(en.sourcesSmbSetupSearching), findsOneWidget);
      expect(find.text(en.sourcesSmbSetupNotListed), findsNothing);
      await t.pump(kSearchPatience);
      await settle(t, 6);
      expect(find.text(en.sourcesSmbSetupSearching), findsNothing);
      expect(find.text(en.sourcesSmbSetupNobody), findsOneWidget);
      expect(find.text(en.sourcesSmbSetupNotListed), findsOneWidget);
    });

    testWidgets('«Back» of the device goes one step back', (t) async {
      await _open(t, discovery: _nas);
      await _startSmb(t, en);
      await _enter(t, 'smb-server', '192.168.1.10');
      await _tapKey(t, 'smb-next');
      await _signIn(t);
      await _tapKey(t, 'smb-share-Media');
      expect(find.text(en.sourcesSmbSetupStep(3, 3)), findsOneWidget);
      expect(find.byKey(const ValueKey('smb-use-folder')), findsOneWidget);
      Future<void> back() async {
        await t.binding.handlePopRoute();
        await settle(t, 6);
      }

      // Out of the folder, to the sign-in with its answers, to the address.
      await back();
      expect(find.byKey(const ValueKey('smb-share-Media')), findsOneWidget);
      await back();
      expect(find.text(en.sourcesSmbSetupStep(2, 3)), findsOneWidget);
      String text(String key) => t
          .widget<EditableText>(
            find.descendant(
              of: find.byKey(ValueKey(key)),
              matching: find.byType(EditableText),
            ),
          )
          .controller
          .text;
      expect(text('smb-user'), isNotEmpty);
      expect(text('smb-password'), isNotEmpty);
      await back();
      expect(find.text(en.sourcesSmbSetupStep(1, 3)), findsOneWidget);
      expect(text('smb-server'), '192.168.1.10');
      // The kinds, the places, and only then the window closes.
      await back();
      expect(find.byKey(const ValueKey('source-kind-smb')), findsOneWidget);
      await back();
      expect(
        find.byKey(const ValueKey('source-place-network')),
        findsOneWidget,
      );
      await back();
      expect(find.byKey(const ValueKey('source-place-network')), findsNothing);
      expect(t.takeException(), isNull);
    });

    testWidgets('Windows names the firewall', (t) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        await _open(t, discovery: const _SilentDiscovery());
        await _startSmb(t, en);
        final text = t
            .widget<Text>(
              find.descendant(
                of: find.byKey(const ValueKey('smb-discovery-empty')),
                matching: find.byType(Text),
              ),
            )
            .data!;
        expect(text, contains(en.sourcesSmbSetupSearching));
        await _tapKey(t, 'smb-discovery-help');
        expect(find.text(en.sourcesSmbSetupWindowsFirewall), findsOneWidget);
        await capture(t, 'ui-029/02-search-hint-windows');
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });

  group('screenshots', () {
    for (final (name, ff, size, dpr) in <(String, FormFactor, Size, double)>[
      ('desktop', FormFactor.desktop, const Size(1280, 800), 1),
      ('phone', FormFactor.phone, const Size(390, 844), 2),
      ('tv', FormFactor.tv, const Size(1920, 1080), 1),
    ]) {
      testWidgets('steps on $name', (t) async {
        await _open(
          t,
          size: size,
          formFactor: ff,
          discovery: _nas,
          locale: const Locale('ru'),
          dpr: dpr,
        );
        await _startSmb(t, ru);
        await capture(t, 'smb-easy/01-server-$name');
        await _tapKey(t, 'smb-server-192.168.1.10');
        await _enter(t, 'smb-user', 'alex');
        await _enter(t, 'smb-password', 'secret');
        await settle(t, 2);
        await capture(t, 'smb-easy/02-sign-in-$name');
        await _tapKey(t, 'smb-connect');
        await capture(t, 'smb-easy/03-shared-folders-$name');
        await _tapKey(t, 'smb-share-smb_shared');
        await _tapKey(t, 'smb-folder-torrents');
        await _tapKey(t, 'smb-folder-downloads');
        await capture(t, 'smb-easy/04-use-this-folder-$name');
      });
    }

    testWidgets('typed path, wrong password and the fix on desktop', (t) async {
      final services = await _open(t, locale: const Locale('ru'));
      await _startSmb(t, ru);
      // The owner's case: a path as on the server's disk, found by itself.
      await _enter(t, 'smb-server', '192.168.1.10');
      await _enter(t, 'smb-path', '/home/alex/smb_shared/torrents/downloads');
      await settle(t, 2);
      await capture(t, 'smb-easy/05-typed-path-desktop');
      await _tapKey(t, 'smb-next');
      await _enter(t, 'smb-user', 'alex');
      await _enter(t, 'smb-password', 'wrong');
      await _tapKey(t, 'smb-connect');
      await capture(t, 'smb-easy/06-wrong-password-desktop');
      await _enter(t, 'smb-password', 'secret');
      await _tapKey(t, 'smb-connect');
      await capture(t, 'smb-easy/07-path-found-desktop');
      await _tapKey(t, 'smb-use-folder');

      // A source saved with the wrong share before UI-028.
      final m = await services.createSource(
        const SourceDraft(
          type: SourceType.smb,
          name: 'Фильмы',
          address: 'smb://192.168.1.10/home/alex/smb_shared/torrents/downloads',
          username: 'alex',
          password: 'secret',
        ),
      );
      await _sourcesWithBroken(t, services, ru, m.id);
      final fix = find.byKey(ValueKey('source-fix-folder-${m.id}'));
      await t.ensureVisible(fix);
      await settle(t, 2);
      await capture(t, 'smb-easy/08-broken-source-desktop');
      await t.tap(fix);
      await settle(t, 6);
      await capture(t, 'smb-easy/09-fix-picker-desktop');
    });
  });
}
