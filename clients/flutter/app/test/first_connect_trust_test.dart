// SPDX-License-Identifier: MPL-2.0
//
// BUG-046 in the app: the first connection to the own server.
// - Over plain `http://` the password (and on a new server the setup code)
//   would cross the network readable: the sign-in form and the owner step
//   of the setup say so and send nothing until the user ticks that they
//   understand.
// - Over HTTPS the setup code proves the server: the owner step says so,
//   and when the server does not prove it (a wrong code, or a man in the
//   middle) the error says what it means instead of «wrong certificate».

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/screens/kinolune_source_form.dart';
import 'package:kinolune/screens/server_setup_screen.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/discovery.dart';
import 'package:kinolune/sources/kinolune_link.dart';
import 'package:kinolune/sources/server_admin.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:kinolune/widgets/form_window.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

const _fp =
    'sha256:00bb000000000000000000000000000000000000000000000000000000000046';
const _code = 'K7QM-2XPA-9RTD-4HWE';

class _Link implements KinoluneLink {
  _Link({required this.plainHttp});

  final bool plainHttp;
  final calls = <String>[];

  @override
  Future<KinoluneServerInfo> probe(String address) async {
    calls.add('probe $address');
    return KinoluneServerInfo(
      address: '${plainHttp ? 'http' : 'https'}://$address:8487',
      version: '0.3.0',
      fingerprint: plainHttp ? null : _fp,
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
    calls.add('signIn $address $fingerprint $username');
    return ManagedSource(
      id: '46',
      type: SourceType.kinolune,
      name: name ?? 'Kinolune',
      address: address,
      username: username,
      hasPassword: true,
    );
  }

  @override
  Future<ManagedSource> signInAgain(
    String id, {
    required String address,
    String? fingerprint,
    required String username,
    required String password,
    String? name,
  }) => throw UnimplementedError();
}

/// A new server; [setup] fails with [error] after recording the call, so
/// the tests stay on the owner step.
class _Setup implements ServerSetupLink {
  _Setup({required this.plainHttp, required this.error});

  final bool plainHttp;
  final ServerAdminException error;
  final calls = <String>[];

  @override
  Future<ServerCompat> compat(String address, {String? fingerprint}) async =>
      const ServerCompat(serverMajor: 1);

  @override
  Future<ServerProbe> probe(String address, {String? fingerprint}) async =>
      ServerProbe(
        address: '${plainHttp ? 'http' : 'https'}://$address',
        version: '0.3.0',
        fingerprint: plainHttp ? null : _fp,
        setupRequired: true,
      );

  @override
  Future<ServerSession> setup({
    required String address,
    String? fingerprint,
    required String name,
    required String password,
    String? setupCode,
  }) async {
    calls.add('setup $address $fingerprint $name $setupCode');
    throw error;
  }

  @override
  Future<ServerSession> signIn({
    required String address,
    String? fingerprint,
    required String name,
    required String password,
  }) => throw UnimplementedError();

  @override
  Future<ServerSession> signInToSource({
    required String sourceId,
    required String name,
    required String password,
  }) => throw UnimplementedError();
}

DiscoveredServer _server({required bool plainHttp}) => DiscoveredServer(
  name: 'Living room',
  host: '192.168.1.50',
  port: 8487,
  id: 'srv-46',
  fingerprint: plainHttp ? null : _fp,
  needsSetup: true,
);

Future<void> _enter(WidgetTester tester, String key, String text) async {
  final f = find.byKey(ValueKey(key));
  await tester.ensureVisible(f);
  await tester.enterText(f, text);
  await tester.pump();
}

Future<void> _tap(WidgetTester tester, String key) async {
  final f = find.byKey(ValueKey(key));
  await tester.ensureVisible(f);
  await settle(tester, 2);
  await tester.tap(f);
  await settle(tester, 6);
}

bool _enabled(WidgetTester tester, String key) =>
    switch (tester.widget(find.byKey(ValueKey(key)))) {
      final ButtonStyleButton b => b.onPressed != null,
      final KButton b => b.onPressed != null,
      final FormAction b => b.works,
      final w => throw StateError('no button under $key: $w'),
    };

Future<void> _openForm(WidgetTester tester, _Link link) async {
  setSurface(tester, const Size(1280, 900));
  final services = await demoServices(kinolune: link);
  await tester.pumpWidget(testApp(services, section: Section.settings));
  await settle(tester);
  final l = lookupAppLocalizations(const Locale('en'));
  await tester.tap(find.text(l.addSourceTitle).first);
  await settle(tester, 4);
  await pickSourceKind(tester, SourceType.kinolune);
  await settle(tester, 4);
  expect(find.byType(KinoluneSourceForm), findsOneWidget);
  await _enter(tester, 'kinolune-address', 'nas.local');
  await _tap(tester, 'kinolune-submit');
  await _enter(tester, 'kinolune-user', 'kira');
  await _enter(tester, 'kinolune-password', 'secret');
}

Future<void> _openSetup(WidgetTester tester, _Setup setup) async {
  setSurface(tester, const Size(1280, 900));
  final services = await demoServices(serverSetup: setup);
  await tester.pumpWidget(testApp(services));
  await settle(tester);
  final context = tester.element(find.byType(AppShell));
  // Not awaited: the route stays open while the test runs.
  // ignore: unawaited_futures
  openServerSetup(context, _server(plainHttp: setup.plainHttp));
  await settle(tester, 6);
  expect(find.byType(ServerSetupScreen), findsOneWidget);
  await _enter(tester, 'server-owner-code', _code);
  await _enter(tester, 'server-owner-name', 'Denys');
  await _enter(tester, 'server-owner-password', 'a long home password');
}

void main() {
  setUpAll(loadAppFonts);
  final l = lookupAppLocalizations(const Locale('en'));

  testWidgets('sign-in over plain HTTP waits for the tick', (tester) async {
    final link = _Link(plainHttp: true);
    await _openForm(tester, link);
    expect(find.byKey(const ValueKey('plain-http-warning')), findsOneWidget);
    expect(find.text(l.sourcesKinolunePlainHttp), findsOneWidget);
    expect(find.text(l.sourcesFirstConnectPlainHttpBody), findsOneWidget);
    expect(find.byKey(const ValueKey('kinolune-fingerprint')), findsNothing);

    // Nothing is sent: neither the button nor Enter in the password.
    expect(_enabled(tester, 'kinolune-submit'), isFalse);
    await tester.tap(find.byKey(const ValueKey('kinolune-password')));
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester, 4);
    expect(link.calls, ['probe nas.local']);

    await _tap(tester, 'plain-http-ack');
    expect(_enabled(tester, 'kinolune-submit'), isTrue);
    await _tap(tester, 'kinolune-submit');
    expect(link.calls, [
      'probe nas.local',
      'signIn http://nas.local:8487 null kira',
    ]);
    expect(find.byType(KinoluneSourceForm), findsNothing);
  });

  testWidgets('sign-in over HTTPS needs no tick', (tester) async {
    final link = _Link(plainHttp: false);
    await _openForm(tester, link);
    expect(find.byKey(const ValueKey('plain-http-warning')), findsNothing);
    // The certificate is folded away (BUG-488).
    expect(find.byKey(const ValueKey('kinolune-more')), findsOneWidget);
    expect(_enabled(tester, 'kinolune-submit'), isTrue);
    await _tap(tester, 'kinolune-submit');
    expect(link.calls.last, 'signIn https://nas.local:8487 $_fp kira');
  });

  testWidgets('a typed address of a server without an owner opens its setup, '
      'not a sign-in nobody has (BUG-480)', (tester) async {
    setSurface(tester, const Size(1280, 900));
    final services = await demoServices(
      kinolune: _Link(plainHttp: false),
      serverSetup: _Setup(
        plainHttp: false,
        error: const ServerAdminException(ServerErrorCode.network),
      ),
    );
    await tester.pumpWidget(testApp(services, section: Section.settings));
    await settle(tester);
    final l = lookupAppLocalizations(const Locale('en'));
    await tester.tap(find.text(l.addSourceTitle).first);
    await settle(tester, 4);
    await pickSourceKind(tester, SourceType.kinolune);
    await settle(tester, 4);
    await _enter(tester, 'kinolune-address', 'nas.local');
    await _tap(tester, 'kinolune-submit');
    expect(find.byType(ServerSetupScreen), findsOneWidget);
    expect(find.byKey(const ValueKey('server-owner-code')), findsOneWidget);
    // Not done: back at the address.
    Navigator.of(tester.element(find.byType(ServerSetupScreen))).pop(false);
    await settle(tester, 6);
    expect(find.byType(KinoluneSourceForm), findsOneWidget);
    expect(find.byKey(const ValueKey('kinolune-password')), findsNothing);
    expect(_enabled(tester, 'kinolune-submit'), isTrue);
  });

  testWidgets('the setup of a server over plain HTTP waits for the tick', (
    tester,
  ) async {
    final setup = _Setup(
      plainHttp: true,
      error: const ServerAdminException(ServerErrorCode.forbidden, 'code'),
    );
    await _openSetup(tester, setup);
    expect(find.byKey(const ValueKey('plain-http-warning')), findsOneWidget);
    expect(find.text(l.sourcesFirstConnectPlainHttpSetupBody), findsOneWidget);
    // No way on, neither with the button nor with Enter in the field.
    expect(_enabled(tester, 'server-owner-submit'), isFalse);
    await tester.tap(find.byKey(const ValueKey('server-owner-password')));
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester, 4);
    expect(setup.calls, isEmpty);

    await _tap(tester, 'plain-http-ack');
    await _tap(tester, 'server-owner-submit');
    expect(setup.calls, ['setup http://192.168.1.50:8487 null Denys $_code']);
    expect(find.text(l.serverSetupErrorCode), findsOneWidget);
  });

  testWidgets('over HTTPS the code proves the server; a failed proof is '
      'said in words', (tester) async {
    final setup = _Setup(
      plainHttp: false,
      error: const ServerAdminException(ServerErrorCode.untrusted, 'proof'),
    );
    await _openSetup(tester, setup);
    expect(find.byKey(const ValueKey('plain-http-warning')), findsNothing);
    expect(_enabled(tester, 'server-owner-submit'), isTrue);
    await _tap(tester, 'server-owner-submit');
    expect(setup.calls, ['setup https://192.168.1.50:8487 $_fp Denys $_code']);
    expect(find.text(l.sourcesFirstConnectProofFailed), findsOneWidget);
    expect(find.text(l.serverSetupErrorUntrusted), findsNothing);
  });
}
