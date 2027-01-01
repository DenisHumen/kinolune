// SPDX-License-Identifier: MPL-2.0
//
// SRV-006 in the app: adding the own Kinolune server — the server's
// version and certificate fingerprint first, then the sign-in; editing
// signs in again.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/screens/add_source_dialog.dart';
import 'package:kinolune/screens/kinolune_source_form.dart';
import 'package:kinolune/screens/server_setup_screen.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/core_source_manager.dart';
import 'package:kinolune/sources/kinolune_link.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

final en = lookupAppLocalizations(const Locale('en'));

const _fp =
    'sha256:5f1e0000000000000000000000000000000000000000000000000000000000aa';

class FakeKinoluneLink implements KinoluneLink {
  final calls = <String>[];
  bool plainHttp = false;
  bool setupRequired = false;

  ManagedSource _source(String id, String? name) => ManagedSource(
    id: id,
    type: SourceType.kinolune,
    name: name ?? 'Kinolune',
    address: 'https://nas.local:8487',
    username: 'kira',
    hasPassword: true,
  );

  @override
  Future<KinoluneServerInfo> probe(String address) async {
    calls.add('probe $address');
    if (address == 'nowhere') {
      throw const SourceException(SourceErrorCode.unreachable, 'no answer');
    }
    return KinoluneServerInfo(
      address: 'https://$address:8487',
      version: '0.2.0',
      fingerprint: plainHttp ? null : _fp,
      setupRequired: setupRequired,
    );
  }

  @override
  Future<ManagedSource> signIn({
    required String address,
    String? fingerprint,
    required String username,
    required String password,
    String? name,
  }) async {
    calls.add('signIn $address $fingerprint $username ${password.length}');
    if (password != 'secret') {
      throw const SourceException(SourceErrorCode.authFailed, 'wrong');
    }
    return _source('77', name);
  }

  @override
  Future<ManagedSource> signInAgain(
    String id, {
    required String address,
    String? fingerprint,
    required String username,
    required String password,
    String? name,
  }) async {
    calls.add('again $id $address $username');
    return _source(id, name);
  }
}

Future<void> _enter(WidgetTester tester, String key, String text) async {
  await tester.ensureVisible(find.byKey(ValueKey(key)));
  await tester.enterText(find.byKey(ValueKey(key)), text);
  await tester.pump();
}

Future<void> _submit(WidgetTester tester) async {
  await tester.ensureVisible(find.byKey(const ValueKey('kinolune-submit')));
  await tester.tap(find.byKey(const ValueKey('kinolune-submit')));
  await settle(tester, 8);
}

Future<void> _openForm(WidgetTester tester, FakeKinoluneLink link) async {
  setSurface(tester, const Size(1280, 900));
  final services = await demoServices(kinolune: link);
  await tester.pumpWidget(testApp(services, section: Section.settings));
  await settle(tester);
  await tester.tap(find.text(en.addSourceTitle).first);
  await settle(tester, 4);
  await pickSourceKind(tester, SourceType.kinolune);
  await settle(tester, 4);
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('the server shows its fingerprint, then the sign-in adds it', (
    tester,
  ) async {
    final link = FakeKinoluneLink();
    await _openForm(tester, link);
    expect(find.byType(KinoluneSourceForm), findsOneWidget);
    expect(find.byKey(const ValueKey('kinolune-password')), findsNothing);

    // A server that does not answer: an error, no sign-in fields.
    await _enter(tester, 'kinolune-address', 'nowhere');
    await _submit(tester);
    expect(find.byKey(const ValueKey('kinolune-password')), findsNothing);
    expect(find.text(en.sourcesErrorUnreachable), findsOneWidget);

    await _enter(tester, 'kinolune-address', 'nas.local');
    await _submit(tester);
    expect(find.text(en.sourcesKinoluneFound('0.2.0')), findsOneWidget);
    // BUG-488: only a name and a password are asked for.
    expect(find.text(_fp), findsNothing);

    await _enter(tester, 'kinolune-user', 'kira');
    await _enter(tester, 'kinolune-password', 'wrong');
    await _submit(tester);
    expect(find.byType(KinoluneSourceForm), findsOneWidget);
    expect(find.text(en.sourcesErrorAuth), findsOneWidget);

    await _enter(tester, 'kinolune-password', 'secret');
    // The name and the certificate are folded away.
    await tester.ensureVisible(find.byKey(const ValueKey('kinolune-more')));
    await tester.tap(find.byKey(const ValueKey('kinolune-more')));
    await settle(tester);
    expect(find.text(_fp), findsOneWidget);
    expect(find.text(en.sourcesKinoluneFingerprintHow), findsOneWidget);
    await _enter(tester, 'kinolune-name', 'Home server');
    await _submit(tester);
    expect(find.byType(KinoluneSourceForm), findsNothing);
    expect(link.calls, [
      'probe nowhere',
      'probe nas.local',
      'signIn https://nas.local:8487 $_fp kira 5',
      'signIn https://nas.local:8487 $_fp kira 6',
    ]);
  });

  testWidgets('a new name needs no password; a new sign-in is one tap away', (
    tester,
  ) async {
    setSurface(tester, const Size(1280, 900));
    final link = FakeKinoluneLink();
    final services = await demoServices(kinolune: link);
    final manager = services.sourceManager as FakeSourceManager;
    final saved = await manager.create(
      const SourceDraft(
        type: SourceType.kinolune,
        name: 'Kinolune',
        address: 'https://nas.local:8487',
        username: 'kira',
        tlsPin: _fp,
      ),
    );
    await services.refreshSources();
    await tester.pumpWidget(testApp(services, section: Section.settings));
    await settle(tester);
    Future<void> open() async {
      final context = tester.element(find.byType(AppShell));
      unawaited(
        showEditSourceDialog(context, services.managedSource(saved.id)!),
      );
      await settle(tester, 8);
    }

    await open();
    expect(find.text(en.commonSave), findsOneWidget);
    await _enter(tester, 'kinolune-name', 'Home server');
    await _submit(tester);
    expect(find.byType(KinoluneSourceForm), findsNothing);
    expect(link.calls, isEmpty);
    expect(manager.drafts.last.name, 'Home server');
    expect(manager.drafts.last.password, isNull);
    // The certificate the user trusts goes to the core with the name.
    expect(CoreSourceManager.inputOf(manager.drafts.last).options.tlsPin, _fp);

    await open();
    await tester.tap(find.byKey(const ValueKey('kinolune-relink')));
    await settle(tester, 8);
    expect(find.byKey(const ValueKey('kinolune-password')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('form-back')));
    await settle(tester, 8);
    // Another address: there is something to sign in for.
    await _enter(tester, 'kinolune-address', 'other.local');
    expect(find.byKey(const ValueKey('kinolune-relink')), findsNothing);
    expect(find.text(en.sourcesKinoluneConnect), findsOneWidget);
  });

  testWidgets('no address: the field says so (BUG-732)', (tester) async {
    final link = FakeKinoluneLink();
    await _openForm(tester, link);
    await _submit(tester);
    expect(find.text(en.sourcesFormErrorUrlEmpty), findsOneWidget);
    expect(link.calls, isEmpty);
    await _enter(tester, 'kinolune-address', 'nas.local');
    expect(find.text(en.sourcesFormErrorUrlEmpty), findsNothing);
  });

  testWidgets('plain HTTP is said out loud', (tester) async {
    final link = FakeKinoluneLink()..plainHttp = true;
    await _openForm(tester, link);
    await _enter(tester, 'kinolune-address', 'nas.local');
    await _submit(tester);
    expect(find.text(en.sourcesKinolunePlainHttp), findsOneWidget);
    expect(find.byKey(const ValueKey('kinolune-fingerprint')), findsNothing);
  });

  testWidgets('a server without an owner is set up, not signed in to '
      '(BUG-639)', (tester) async {
    final link = FakeKinoluneLink()..setupRequired = true;
    await _openForm(tester, link);
    await _enter(tester, 'kinolune-address', 'nas.local');
    await _submit(tester);
    expect(find.byKey(const ValueKey('kinolune-no-owner')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('kinolune-more')));
    await tester.tap(find.byKey(const ValueKey('kinolune-more')));
    await settle(tester);
    expect(find.text(_fp), findsOneWidget);
    expect(find.byKey(const ValueKey('kinolune-password')), findsNothing);
    expect(find.text(en.serverSetupFoundAction), findsOneWidget);

    await _submit(tester);
    expect(find.byType(KinoluneSourceForm), findsNothing);
    final setup = tester.widget<ServerSetupScreen>(
      find.byType(ServerSetupScreen),
    );
    expect(setup.server.host, 'nas.local');
    expect(setup.server.fingerprint, _fp);
    expect(link.calls, ['probe nas.local']);
  });

  testWidgets('without the core client the kind is marked unavailable', (
    tester,
  ) async {
    final services = await demoServices();
    expect(
      sourceKindBadge(en, services, SourceType.kinolune),
      en.sourcesUnavailableReduced,
    );
    final withLink = await demoServices(kinolune: FakeKinoluneLink());
    expect(sourceKindBadge(en, withLink, SourceType.kinolune), isNull);
  });

  testWidgets('signed in again: the old error goes at once (BUG-640)', (
    tester,
  ) async {
    final services = await demoServices(kinolune: FakeKinoluneLink());
    final manager = services.sourceManager as FakeSourceManager;
    final id = services.managedSources.first.id;
    manager.nextError = const SourceException(
      SourceErrorCode.authFailed,
      'not signed in',
    );
    await services.checkSource(id);
    expect(services.managedSource(id)!.status.currentError, isNotNull);

    await services.addedMediaServer(services.managedSource(id)!);
    await settle(tester, 2);
    expect(services.managedSource(id)!.status.currentError, isNull);
    expect(services.managedSource(id)!.status.online, isTrue);
  });

  test('the core kind maps both ways', () {
    expect(SourceType.fromCoreKind('kinolune'), SourceType.kinolune);
    expect(SourceType.kinolune.coreKind, 'kinolune');
    expect(SourceType.kinolune.ownServer, isTrue);
    expect(SourceType.available, contains(SourceType.kinolune));
  });
}
