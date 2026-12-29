// SPDX-License-Identifier: MPL-2.0
//
// SRV-030: «Корзина» of the user's own server in its settings. Not there
// while it is empty or the server does not delete yet; a film comes back
// with its subtitles, goes for good after a question, and a file in the way
// is told in words. On a TV both ways are a menu.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/server_trash_section.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/server_admin.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

class _Session implements ServerSession {
  List<ServerTrashed>? items = [];
  final calls = <String>[];
  ServerErrorCode? fail;

  @override
  Future<List<ServerTrashed>?> trash() async => items;

  Future<void> _take(String what, ServerTrashed t) async {
    if (fail case final code?) throw ServerAdminException(code);
    calls.add('$what ${t.library} ${t.ids.join(',')}');
    items = [...?items]..remove(t);
  }

  @override
  Future<void> restoreTrashed(ServerTrashed item) => _take('restore', item);

  @override
  Future<void> purgeTrashed(ServerTrashed item) => _take('purge', item);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUpAll(loadAppFonts);
  final l = lookupAppLocalizations(const Locale('en'));
  late _Session session;
  var looked = 0;

  Finder key(String k) => find.byKey(ValueKey(k));

  Future<void> open(
    WidgetTester t, {
    FormFactor device = FormFactor.phone,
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
              ServerTrashSection(session: session, onRestored: () => looked++),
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

  setUp(() {
    looked = 0;
    final soon = DateTime.now().add(const Duration(days: 2, hours: 5));
    session = _Session()
      ..items = [
        ServerTrashed(
          library: 1,
          ids: const ['a', 'b'],
          path: 'Movies/Alpha.mkv',
          expiresAt: soon,
        ),
        ServerTrashed(
          library: 2,
          ids: const ['c'],
          path: 'Beta (2001)',
          isFolder: true,
          expiresAt: DateTime.now().add(const Duration(hours: 3)),
        ),
      ];
  });

  testWidgets('nothing while empty, nor from an older server', (t) async {
    for (final items in [<ServerTrashed>[], null]) {
      session.items = items;
      await open(t);
      expect(key('server-trash'), findsNothing);
      expect(find.text(l.filesTrash), findsNothing);
      await close(t);
    }
  });

  testWidgets('a film comes back with its subtitles', (t) async {
    await open(t);
    expect(find.text('Alpha.mkv'), findsOneWidget);
    expect(find.textContaining('Movies · 3 days left'), findsOneWidget);
    expect(find.text('1 day left'), findsOneWidget);
    await t.tap(key('server-trash-restore-a'));
    await settle(t, 6);
    expect(session.calls, ['restore 1 a,b']);
    expect(looked, 1, reason: 'the library looks for it');
    expect(find.text('Alpha.mkv'), findsNothing);
    expect(find.text('Beta (2001)'), findsOneWidget);
    await close(t);
  });

  testWidgets('for good only after a question', (t) async {
    await open(t);
    await t.tap(key('server-trash-delete-c'));
    await settle(t, 6);
    expect(find.text(l.filesDeleteForeverConfirm('Beta (2001)')), findsOne);
    expect(session.calls, isEmpty);
    await t.tap(key('server-trash-confirm'));
    await settle(t, 6);
    expect(session.calls, ['purge 2 c']);
    await close(t);
  });

  testWidgets('a file in the way: said, and the film stays in the trash', (
    t,
  ) async {
    session.fail = ServerErrorCode.conflict;
    await open(t);
    await t.tap(key('server-trash-restore-a'));
    await settle(t, 6);
    expect(find.text(l.serverTrashTaken), findsOneWidget);
    expect(looked, 0);
    expect(find.text('Alpha.mkv'), findsOneWidget);
    await close(t);
  });

  testWidgets('tv: one row for the remote, both ways in its menu', (t) async {
    await open(t, device: FormFactor.tv);
    expect(key('server-trash-restore-a'), findsNothing);
    Focus.of(t.element(find.text('Alpha.mkv'))).requestFocus();
    await settle(t, 2);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(t, 8);
    expect(key('server-trash-delete-a'), findsOneWidget);
    await t.tap(key('server-trash-restore-a'));
    await settle(t, 8);
    expect(session.calls, ['restore 1 a,b']);
    await close(t);
  });
}
