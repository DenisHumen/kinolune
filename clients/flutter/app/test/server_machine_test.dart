// SPDX-License-Identifier: MPL-2.0
//
// UI-086: «О сервере». The system, the address, memory and disks; a disk
// that is almost full in words; nothing of what the server does not say.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/server_machine_section.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/server_admin.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

class _Session implements ServerSession {
  _Session(this.answer);

  final ServerMachine? answer;

  @override
  String get address => 'https://192.168.1.50:8487';

  @override
  Future<ServerMachine?> machine() async => answer;

  String? renamed;

  @override
  Future<String> renameServer(String name) async => renamed = name;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _gb = 1000 * 1000 * 1000;

void main() {
  setUpAll(loadAppFonts);
  final l = lookupAppLocalizations(const Locale('en'));

  Future<void> open(
    WidgetTester t,
    ServerMachine? machine, {
    FormFactor device = FormFactor.phone,
    _Session? session,
    Future<void> Function(String, String)? onRenamed,
  }) async {
    final s = AppServices(
      library: FakeLibrary.items(const []),
      secureStore: MemorySecureStore(),
      playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
    );
    await s.init();
    s.locale.value = const Locale('en');
    device == FormFactor.tv
        ? setSurface(t, const Size(1920, 1080), dpr: 1)
        : setSurface(t, const Size(390, 844), dpr: 2);
    await t.pumpWidget(testApp(s, formFactor: device, section: Section.movies));
    await settle(t, 6);
    Navigator.of(t.element(find.byType(AppShell))).push(
      MaterialPageRoute<void>(
        builder: (_) => Material(
          child: ListView(
            children: [
              ServerMachineSection(
                session: session ?? _Session(machine),
                onRenamed: onRenamed,
              ),
            ],
          ),
        ),
      ),
    );
    await settle(t, 8);
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  }

  for (final device in [FormFactor.phone, FormFactor.tv]) {
    testWidgets('${device.name}: system, address, memory and disks', (t) async {
      await open(
        t,
        const ServerMachine(
          version: '0.1.0-alpha.5',
          kind: ServerMachineKind.service,
          system: 'Fedora Linux 43 (Server)',
          memoryTotal: 16 * _gb,
          memoryAvailable: 9 * _gb,
          watching: 2,
          disks: [
            ServerDisk(
              path: '/mnt/films',
              total: 8000 * _gb,
              available: 90 * _gb,
            ),
            ServerDisk(path: '/', total: 500 * _gb, available: 250 * _gb),
          ],
        ),
        device: device,
      );
      expect(find.text(l.serverMachineTitle), findsOneWidget);
      expect(find.text('Fedora Linux 43 (Server)'), findsOneWidget);
      expect(find.textContaining('0.1.0-alpha.5'), findsOneWidget);
      expect(find.textContaining('192.168.1.50:8487'), findsOneWidget);
      expect(find.text(l.serverMachineMemory), findsOneWidget);
      expect(find.text(l.serverMachineWatching(2)), findsOneWidget);
      expect(find.text('/mnt/films'), findsOneWidget);
      expect(
        find.text(
          '${l.serverMachineFree('90 GB', '8 TB')} · ${l.serverMachineTight}',
        ),
        findsOneWidget,
      );
      await close(t);
    });
  }

  testWidgets('a new name goes to the server, then to the source', (t) async {
    final session = _Session(
      const ServerMachine(
        name: 'nas',
        version: '1',
        kind: ServerMachineKind.service,
      ),
    );
    (String, String)? told;
    await open(
      t,
      null,
      session: session,
      onRenamed: (a, b) async => told = (a, b),
    );
    await t.tap(find.byKey(const ValueKey('server-machine-name')));
    await settle(t, 8);
    await t.enterText(find.byType(EditableText).last, 'Living room');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await settle(t, 8);
    expect(session.renamed, 'Living room');
    expect(told, ('nas', 'Living room'));
    await close(t);
  });

  testWidgets('what is not known is not there', (t) async {
    await open(
      t,
      const ServerMachine(version: '1', kind: ServerMachineKind.container),
    );
    expect(find.text('Docker'), findsOneWidget);
    expect(find.text(l.serverMachineMemory), findsNothing);
    expect(find.byKey(const ValueKey('server-machine-watching')), findsNothing);
    await close(t);
    await open(t, null);
    expect(find.text(l.serverMachineTitle), findsNothing);
    await close(t);
  });
}
