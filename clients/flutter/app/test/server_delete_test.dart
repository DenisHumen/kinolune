// SPDX-License-Identifier: MPL-2.0
//
// SRV-030: «Удалить» of a film that is on the user's own server. Offered
// like anywhere else; the owner deletes to the trash or for good, a device
// that is not signed in as the owner asks for the password once and goes
// on, somebody else is told why not, an old server says to update it.
// BUG-904: a server that keeps its files says why.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/library_item_menu.dart';
import 'package:kinolune/screens/media_delete_ui.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/server_admin.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

const _address = 'https://192.168.1.50:8487';
const _password = 'a long home password';

final _film = LibraryItem(
  id: 'm-alpha',
  kind: ItemKind.movie,
  title: 'Alpha Station',
  year: 1995,
  filePath: '$_address/Films/Alpha Station/Alpha Station.mkv',
  durationMs: 100 * 60000,
  addedAt: DateTime(2026, 11, 5),
);

class _Session implements ServerSession {
  var ended = false;

  @override
  String get address => _address;

  @override
  String get user => 'Anna';

  @override
  Future<void> signOut() async => ended = true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Opened at home; away from it the sign-out gets no answer.
class _AwaySession extends _Session {
  @override
  Future<void> signOut() {
    ended = true;
    return Completer<void>().future;
  }
}

class _Setup implements ServerSetupLink {
  final names = <String>[];
  final sources = <String>[];

  @override
  Future<ServerSession> signInToSource({
    required String sourceId,
    required String name,
    required String password,
  }) async {
    sources.add(sourceId);
    names.add(name);
    if (password != _password) {
      throw const ServerAdminException(ServerErrorCode.unauthorized);
    }
    return _Session();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUpAll(loadAppFonts);
  final l = lookupAppLocalizations(const Locale('en'));
  late FakeLibrary lib;
  late _Setup setup;
  late AppServices s;

  Finder key(String k) => find.byKey(ValueKey(k));

  Future<void> open(
    WidgetTester t, {
    FormFactor device = FormFactor.phone,
  }) async {
    lib = FakeLibrary.items([_film]);
    setup = _Setup();
    final manager = FakeSourceManager(lib);
    await manager.create(
      const SourceDraft(
        type: SourceType.kinolune,
        name: 'Home',
        address: _address,
        username: 'Anna',
      ),
    );
    s = AppServices(
      library: lib,
      secureStore: MemorySecureStore(),
      playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
      sourceManager: manager,
      serverSetup: setup,
      clock: () => DateTime(2026, 11, 14, 12),
    );
    await s.init();
    s.locale.value = const Locale('en');
    device == FormFactor.tv
        ? setSurface(t, const Size(1920, 1080), dpr: 1)
        : setSurface(t, const Size(390, 844), dpr: 2);
    await t.pumpWidget(testApp(s, formFactor: device, section: Section.movies));
    await settle(t, 8);
    final context = t.element(find.byType(AppShell));
    showLibraryItemMenu(context, _film, position: const Offset(100, 100));
    await settle(t, 8);
    await t.ensureVisible(key('item-menu-deleteMedia'));
    await settle(t, 2);
    await t.tap(key('item-menu-deleteMedia'));
    await settle(t, 8);
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  }

  Future<void> signIn(WidgetTester t, String password) async {
    await t.enterText(key('server-owner-password'), password);
    await t.tap(key('server-owner-sign-in'));
    await settle(t, 8);
  }

  for (final device in [FormFactor.phone, FormFactor.tv]) {
    for (final permanent in [true, false]) {
      testWidgets('${device.name}: the owner deletes, for good: $permanent', (
        t,
      ) async {
        await open(t, device: device);
        expect(mediaDeleteGuess(s, _film), MediaDeleteOffer.offered);
        expect(find.byKey(mediaDeletePermanentKey), findsOneWidget);
        expect(find.byKey(mediaDeleteTrashKey), findsOneWidget);
        await t.tap(
          find.byKey(permanent ? mediaDeletePermanentKey : mediaDeleteTrashKey),
        );
        await settle(t, 8);
        expect(lib.deleteCalls.single.$2, permanent);
        expect(await lib.item(_film.id), isNull);
        expect(setup.names, isEmpty, reason: 'no password asked');
        await close(t);
      });
    }
  }

  testWidgets('not signed in as the owner: the password once, then on', (
    t,
  ) async {
    MediaDeleteError? refusal() =>
        s.serverSessions.of(_address) == null ? MediaDeleteError.denied : null;
    await open(t);
    // The menu of [open] asked before the refusal was set: start over.
    await t.tap(find.byKey(mediaDeleteCancelKey));
    await settle(t, 6);
    lib.deleteRefusal = refusal;
    final context = t.element(find.byType(AppShell));
    final done = confirmDeleteMedia(context, _film);
    await settle(t, 8);
    expect(key('server-owner'), findsOneWidget);
    expect(find.text(l.libraryDeleteOwnerPassword), findsOneWidget);
    expect(find.text(l.serverManageSignInBody), findsNothing);
    expect(find.byKey(mediaDeleteDialogKey), findsNothing);
    await signIn(t, 'a wrong one');
    expect(key('server-owner-error'), findsOneWidget);
    await signIn(t, _password);
    expect(key('server-owner'), findsNothing);
    expect(find.byKey(mediaDeleteDialogKey), findsOneWidget);
    await t.tap(find.byKey(mediaDeletePermanentKey));
    await settle(t, 8);
    expect(await done, isTrue);
    expect(setup.names, ['Anna', 'Anna'], reason: 'not asked again');
    // Over the way of the source, not to its home address (BUG-904).
    final home = s.managedSources.singleWhere(
      (m) => m.type == SourceType.kinolune,
    );
    expect(setup.sources.toSet(), {home.id});
    expect(lib.deleteCalls.single.$2, isTrue);
    await close(t);
  });

  testWidgets('a session from home that does not answer is not waited for', (
    t,
  ) async {
    await open(t);
    await t.tap(find.byKey(mediaDeleteCancelKey));
    await settle(t, 6);
    final old = _AwaySession();
    s.serverSessions.keep(old);
    lib.deleteRefusal = () => MediaDeleteError.denied;
    final done = confirmDeleteMedia(t.element(find.byType(AppShell)), _film);
    await settle(t, 8);
    expect(old.ended, isTrue);
    expect(key('server-owner'), findsOneWidget);
    Navigator.of(t.element(key('server-owner'))).pop();
    await settle(t, 8);
    expect(await done, isFalse);
    await close(t);
  });

  testWidgets('the sign-in closed: nothing goes', (t) async {
    await open(t);
    await t.tap(find.byKey(mediaDeleteCancelKey));
    await settle(t, 6);
    lib.deleteRefusal = () => MediaDeleteError.denied;
    final done = confirmDeleteMedia(t.element(find.byType(AppShell)), _film);
    await settle(t, 8);
    Navigator.of(t.element(key('server-owner'))).pop();
    await settle(t, 8);
    expect(await done, isFalse);
    expect(lib.deleteCalls, isEmpty);
    expect(await lib.item(_film.id), isNotNull);
    await close(t);
  });

  testWidgets('somebody else and an old server: the reason', (t) async {
    await open(t);
    await t.tap(find.byKey(mediaDeleteCancelKey));
    await settle(t, 6);
    final context = t.element(find.byType(AppShell));

    lib.deleteRefusal = () => MediaDeleteError.denied;
    var done = confirmDeleteMedia(context, _film);
    await settle(t, 8);
    await signIn(t, _password);
    expect(await done, isFalse);
    expect(find.text(l.libraryDeleteOwnerOnly), findsOneWidget);
    ScaffoldMessenger.of(context).clearSnackBars();
    await settle(t, 6);

    lib.deleteRefusal = () => MediaDeleteError.outdated;
    done = confirmDeleteMedia(context, _film);
    await settle(t, 8);
    expect(await done, isFalse);
    expect(find.text(l.libraryDeleteOutdated), findsOneWidget);
    expect(lib.deleteCalls, isEmpty);
    await close(t);
  });

  testWidgets('deleting switched off, a folder without the right to write', (
    t,
  ) async {
    await open(t);
    await t.tap(find.byKey(mediaDeleteCancelKey));
    await settle(t, 6);
    final context = t.element(find.byType(AppShell));

    Future<void> refused(
      MediaDeleteError error,
      String message,
      String text,
    ) async {
      lib
        ..deleteRefusal = (() => error)
        ..deleteRefusalMessage = message;
      final done = confirmDeleteMedia(context, _film);
      await settle(t, 8);
      expect(await done, isFalse);
      expect(find.text(text), findsOneWidget);
      ScaffoldMessenger.of(context).clearSnackBars();
      await settle(t, 6);
    }

    await refused(
      MediaDeleteError.off,
      'delete_off: deleting is switched off at the source',
      l.libraryDeleteOff,
    );
    await refused(
      MediaDeleteError.readOnly,
      'read_only: folder=/media/Films',
      l.libraryDeleteReadOnlyFolder('/media/Films'),
    );
    await refused(
      MediaDeleteError.readOnly,
      'read_only: the source keeps its files',
      l.libraryDeleteReadOnly,
    );
    await refused(
      MediaDeleteError.signedOut,
      'signed_out: the session has ended',
      l.sourcesErrorSignedOut,
    );
    expect(setup.names, isEmpty, reason: 'a password does not help');
    expect(lib.deleteCalls, isEmpty);
    await close(t);
  });
}
