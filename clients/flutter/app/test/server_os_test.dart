// SPDX-License-Identifier: MPL-2.0
//
// DIST-035: «Kinolune OS» in «Настройки → Сервер → <сервер>»: what runs and
// what waits, install now or in the window, go back, the channel and what
// happens by itself; the restart (the server goes away and comes back with
// the new version); no section on another system. On phone, desktop and TV,
// in ru, en and uk.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/server_os_section.dart';
import 'package:kinolune/sources/server_admin.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

ServerOsUpdate _os({
  ServerOsState state = ServerOsState.available,
  String version = '45.1',
  String? available = '45.2',
  String? previous = '45.0',
  String? operation,
  String? error,
  bool later = false,
  String channel = 'stable',
  String auto = 'download',
  int watching = 0,
  bool disksBusy = false,
}) => ServerOsUpdate(
  state: state,
  version: version,
  availableVersion: available,
  previousVersion: previous,
  operation: operation,
  error: error,
  installLater: later,
  lastCheck: DateTime.utc(2026, 12, 1, 3),
  channel: channel,
  auto: auto,
  window: '03:00-05:00',
  watching: watching,
  disksBusy: disksBusy,
);

class _Session implements ServerSession {
  _Session(this.os);

  ServerOsUpdate? os;
  final calls = <String>[];

  /// The server does not answer.
  bool away = false;
  ServerAdminException? fail;

  @override
  String get address => 'https://192.168.1.50:8487';

  @override
  Future<ServerOsUpdate?> osUpdate() async {
    calls.add('get');
    if (away) throw const ServerAdminException(ServerErrorCode.network, 'away');
    return os;
  }

  @override
  Future<ServerOsUpdate> osUpdateDo(ServerOsAction action) async {
    calls.add(action.name);
    if (fail case final e?) throw e;
    return os = switch (action) {
      ServerOsAction.installLater => _os(later: true),
      ServerOsAction.install => _os(operation: 'apply'),
      ServerOsAction.rollback => _os(operation: 'rollback'),
      _ => _os(),
    };
  }

  @override
  Future<ServerOsUpdate> setOsUpdate({
    String? channel,
    String? auto,
    String? window,
  }) async {
    calls.add('set $channel $auto $window');
    return os = _os(channel: channel ?? 'stable', auto: auto ?? 'download');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _app(ServerSession session, String lang, FormFactor form) =>
    FormFactorScope(
      formFactor: form,
      child: MaterialApp(
        locale: Locale(lang),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: kLocalizationsDelegates,
        home: Scaffold(
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [ServerOsSection(session: session)],
          ),
        ),
      ),
    );

Finder _key(String k) => find.byKey(ValueKey(k));

Future<void> _tap(WidgetTester t, String key) async {
  await t.ensureVisible(_key(key));
  await settle(t, 2);
  await t.tap(_key(key));
  await settle(t, 6);
}

const _sizes = {
  FormFactor.phone: Size(390, 844),
  FormFactor.desktop: Size(1280, 900),
  FormFactor.tv: Size(960, 540),
};

/// Leaves no polling timer behind.
Future<void> _close(WidgetTester t) => t.pumpWidget(const SizedBox());

void main() {
  setUpAll(loadAppFonts);

  for (final form in FormFactor.values) {
    for (final lang in ['ru', 'en', 'uk']) {
      testWidgets('${form.name} $lang: install in the window, cancel, now', (
        t,
      ) async {
        final l = lookupAppLocalizations(Locale(lang));
        setSurface(t, _sizes[form]!);
        final s = _Session(_os(watching: 2));
        await t.pumpWidget(_app(s, lang, form));
        await settle(t);
        expect(find.text(l.serverOsAvailableVersion('45.2')), findsOneWidget);
        expect(find.textContaining(l.serverOsVersion('45.1')), findsOneWidget);

        await _tap(t, 'server-os-later');
        expect(s.calls.last, 'installLater');
        expect(
          find.text(l.serverOsScheduled('03:00', '05:00', '45.2')),
          findsOneWidget,
        );
        expect(_key('server-os-later'), findsNothing);
        await _tap(t, 'server-os-cancel');
        expect(s.calls.last, 'cancel');

        // Now: asked first, with the devices that are watching.
        s.os = _os(watching: 2);
        await t.pumpWidget(_app(s, lang, form));
        await _tap(t, 'server-os-check');
        await _tap(t, 'server-os-install');
        expect(find.textContaining(l.serverOsRestartNote), findsOneWidget);
        await t.tap(find.text(l.commonCancel));
        await settle(t, 6);
        expect(s.calls, isNot(contains('install')));
        await _tap(t, 'server-os-install');
        await _tap(t, 'server-os-confirm');
        expect(s.calls.last, 'install');
        expect(find.text(l.serverOsInstalling), findsOneWidget);
        expect(_key('server-os-check'), findsNothing);
        expect(t.takeException(), isNull);
        await _close(t);
      });
    }
  }

  testWidgets('who is watching is told before the restart', (t) async {
    final l = lookupAppLocalizations(const Locale('ru'));
    setSurface(t, _sizes[FormFactor.desktop]!);
    final s = _Session(_os(watching: 2));
    await t.pumpWidget(_app(s, 'ru', FormFactor.desktop));
    await settle(t);
    await _tap(t, 'server-os-install');
    expect(find.textContaining(l.serverOsWatching(2)), findsOneWidget);
    await _close(t);
  });

  testWidgets('work on the disks is told before the restart', (t) async {
    final l = lookupAppLocalizations(const Locale('ru'));
    setSurface(t, _sizes[FormFactor.desktop]!);
    final s = _Session(_os(disksBusy: true));
    await t.pumpWidget(_app(s, 'ru', FormFactor.desktop));
    await settle(t);
    await _tap(t, 'server-os-install');
    expect(find.textContaining(l.serverOsDisksBusy), findsOneWidget);
    await _close(t);
  });

  testWidgets('the server restarts and comes back with the new version', (
    t,
  ) async {
    final l = lookupAppLocalizations(const Locale('ru'));
    setSurface(t, _sizes[FormFactor.desktop]!);
    final s = _Session(_os());
    await t.pumpWidget(_app(s, 'ru', FormFactor.desktop));
    await settle(t);
    await _tap(t, 'server-os-install');
    await _tap(t, 'server-os-confirm');

    // Away: no error, the same screen keeps asking.
    s.away = true;
    await t.pump(kOsUpdatePoll);
    await settle(t, 3);
    expect(_key('server-os-error'), findsNothing);
    final asked = s.calls.length;
    await t.pump(kOsUpdatePoll);
    expect(s.calls.length, asked + 1);
    // Up again before the update agent of the system: still restarting.
    s
      ..away = false
      ..os = null;
    await t.pump(kOsUpdatePoll);
    await settle(t, 3);
    expect(_key('server-os-state'), findsOneWidget);

    s.os = _os(
      state: ServerOsState.upToDate,
      version: '45.2',
      available: null,
      previous: '45.1',
    );
    await t.pump(kOsUpdatePoll);
    await settle(t, 6);
    expect(find.text(l.serverOsUpToDate), findsOneWidget);
    expect(_key('server-os-install'), findsNothing);
    expect(find.text(l.serverOsRollback('45.1')), findsOneWidget);
    // Nothing more to ask.
    final done = s.calls.length;
    await t.pump(kOsUpdatePoll * 3);
    expect(s.calls.length, done);
  });

  testWidgets('go back asks, then restarts', (t) async {
    final l = lookupAppLocalizations(const Locale('ru'));
    setSurface(t, _sizes[FormFactor.desktop]!);
    final s = _Session(_os(state: ServerOsState.upToDate, available: null));
    await t.pumpWidget(_app(s, 'ru', FormFactor.desktop));
    await settle(t);
    await _tap(t, 'server-os-rollback');
    expect(find.text(l.serverOsRollbackConfirm('45.0')), findsOneWidget);
    await _tap(t, 'server-os-confirm');
    expect(s.calls.last, 'rollback');
    expect(find.text(l.serverOsRollingBack), findsOneWidget);
    await _close(t);
  });

  testWidgets('channel and what happens by itself', (t) async {
    final l = lookupAppLocalizations(const Locale('ru'));
    setSurface(t, _sizes[FormFactor.desktop]!);
    final s = _Session(_os());
    await t.pumpWidget(_app(s, 'ru', FormFactor.desktop));
    await settle(t);
    await _tap(t, 'server-os-channel');
    await t.tap(find.text(l.serverOsChannelBeta).last);
    await settle(t, 6);
    expect(s.calls.last, 'set beta null null');
    await _tap(t, 'server-os-auto');
    await t.tap(find.text(l.serverOsAutoOff).last);
    await settle(t, 6);
    expect(s.calls.last, 'set null off null');
  });

  testWidgets('a busy agent and a failed attempt are said', (t) async {
    final l = lookupAppLocalizations(const Locale('ru'));
    setSurface(t, _sizes[FormFactor.desktop]!);
    final s = _Session(_os(error: 'no route to the registry'))
      ..fail = const ServerAdminException(ServerErrorCode.conflict, 'busy');
    await t.pumpWidget(_app(s, 'ru', FormFactor.desktop));
    await settle(t);
    expect(_key('server-os-last-error'), findsOneWidget);
    await _tap(t, 'server-os-check');
    expect(find.text(l.serverOsBusy), findsOneWidget);
  });

  testWidgets('a server on another system has no section', (t) async {
    setSurface(t, _sizes[FormFactor.desktop]!);
    await t.pumpWidget(_app(_Session(null), 'ru', FormFactor.desktop));
    await settle(t);
    expect(_key('server-os'), findsNothing);
    await t.pumpWidget(
      _app(_Session(_os())..away = true, 'en', FormFactor.desktop),
    );
    await settle(t);
    expect(_key('server-os'), findsNothing);
    expect(_key('server-os-error'), findsNothing);
  });
}
