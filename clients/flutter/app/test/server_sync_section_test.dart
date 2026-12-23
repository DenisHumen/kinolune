// SPDX-License-Identifier: MPL-2.0
//
// SYNC-023: «Синхронизация устройств» on the page of the own server: the
// owner connects it with one button, the family then has the server; a
// server with devices of its own says so; without the core there is nothing.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/screens/server_sync_section.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/sources/server_admin.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

class _Session implements ServerSession {
  int invites = 0;

  /// How many times the server does not answer first.
  int failures = 0;

  @override
  String address = 'https://192.168.1.20:8487';

  @override
  Future<String> serverId() async {
    if (failures-- > 0) throw StateError('no answer');
    return 'srv-1';
  }

  @override
  Future<String> syncInvite() async => 'code-${++invites}';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _connect = ValueKey('server-sync-connect');
const _state = ValueKey('server-sync-state');
const _error = ValueKey('server-sync-error');

Future<void> _open(
  WidgetTester t,
  FakeDeviceSync sync,
  ServerSession session, {
  FormFactor form = FormFactor.desktop,
  String lang = 'en',
  ValueNotifier<int>? revision,
}) async {
  setSurface(t, switch (form) {
    FormFactor.phone => const Size(390, 844),
    FormFactor.desktop => const Size(1280, 900),
    FormFactor.tv => const Size(960, 540),
  });
  final services = AppServices(
    library: FakeLibrary.demo(scanStepDelay: Duration.zero),
    secureStore: MemorySecureStore(),
    sync: sync,
  );
  await services.init();
  await services.setLocale(Locale(lang));
  await t.pumpWidget(testApp(services, formFactor: form));
  await settle(t);
  final nav = t.state<NavigatorState>(find.byType(Navigator).first);
  // Not awaited: the route completes when popped.
  // ignore: unawaited_futures
  nav.push(
    MaterialPageRoute<void>(
      builder: (_) => Scaffold(
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            ValueListenableBuilder(
              valueListenable: revision ?? ValueNotifier(0),
              builder: (_, n, _) => ServerSyncSection(
                session: session,
                revision: n,
                fingerprint: 'ab',
              ),
            ),
          ],
        ),
      ),
    ),
  );
  await settle(t);
}

void main() {
  setUpAll(loadAppFonts);

  for (final form in FormFactor.values) {
    for (final lang in ['ru', 'en', 'uk']) {
      testWidgets('${form.name} $lang: one button connects the server', (
        t,
      ) async {
        final sync = FakeDeviceSync.demo();
        final session = _Session();
        await _open(t, sync, session, form: form, lang: lang);
        expect(find.byKey(_state), findsNothing);
        await t.tap(find.byKey(_connect));
        await settle(t);
        expect(sync.servers, [
          (id: 'srv-1', address: session.address, code: 'code-1'),
        ]);
        expect(sync.devices().last.kind, SyncDeviceKind.server);
        expect(find.byKey(_state), findsOneWidget);
        expect(find.byKey(_connect), findsNothing);
        expect(t.takeException(), isNull);
      });
    }
  }

  testWidgets('a server of the family: only its address is refreshed', (
    t,
  ) async {
    final sync = FakeDeviceSync.demo();
    final session = _Session();
    await connectServerSync(sync, session);
    await _open(t, sync, session);
    expect(find.byKey(_state), findsOneWidget);
    expect(sync.servers.last.code, isEmpty);
    expect(session.invites, 1);
  });

  testWidgets('a server that syncs other devices says so, then works', (
    t,
  ) async {
    final sync = FakeDeviceSync.demo()..serverError = SyncErrorCode.serverInUse;
    await _open(t, sync, _Session());
    await t.tap(find.byKey(_connect));
    await settle(t);
    expect(find.byKey(_error), findsOneWidget);
    expect(find.textContaining('already syncs other devices'), findsOneWidget);

    sync.serverError = null;
    await t.tap(find.byKey(_connect));
    await settle(t);
    expect(find.byKey(_error), findsNothing);
    expect(find.byKey(_state), findsOneWidget);
  });

  testWidgets('a server without TLS is not connected and says why', (t) async {
    final sync = FakeDeviceSync.demo();
    final session = _Session()..address = 'http://192.168.1.20:8487';
    await _open(t, sync, session);
    await t.tap(find.byKey(_connect));
    await settle(t);
    expect(find.textContaining('without encryption'), findsOneWidget);
    expect(session.invites, 0, reason: 'the code never leaves the server');
    expect(sync.servers, isEmpty);
  });

  testWidgets('a server that did not answer shows after the page reloads', (
    t,
  ) async {
    final revision = ValueNotifier(0);
    await _open(
      t,
      FakeDeviceSync.demo(),
      _Session()..failures = 1,
      revision: revision,
    );
    expect(find.byKey(_connect), findsNothing);
    revision.value++;
    await settle(t);
    expect(find.byKey(_connect), findsOneWidget);
  });

  testWidgets('without the core there is no section', (t) async {
    final sync = FakeDeviceSync(id: 'a', name: 'A', available: false);
    await _open(t, sync, _Session());
    expect(find.byKey(const ValueKey('server-sync')), findsNothing);
  });
}
