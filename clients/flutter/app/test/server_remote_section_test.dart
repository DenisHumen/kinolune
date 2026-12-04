// SPDX-License-Identifier: MPL-2.0
//
// SRV-013: «Удалённый доступ» in «Настройки → Сервер → <сервер>». Off by
// default; turning it on saves and checks; the relay choice (no relay,
// the server's relay, the user's own with its URL; Kinolune+ hidden while
// the subscription is hidden); clear status lines: at home, directly,
// through a relay with the quality cap, and why it cannot work. On phone,
// desktop and TV, in ru, en and uk.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/server_remote_section.dart';
import 'package:kinolune/sources/remote_access.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/widgets/kinolune_plus.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

class _Link implements RemoteAccessLink {
  _Link(this.current);

  RemoteAccessState current;
  final calls = <String>[];

  /// What the next [check] finds.
  RemoteAccessState Function(RemoteAccessState)? onCheck;

  @override
  Future<RemoteAccessState> state(String sourceId) async {
    calls.add('state $sourceId');
    return current;
  }

  @override
  Future<RemoteAccessState> save(
    String sourceId,
    RemoteAccessSettings s,
  ) async {
    calls.add(
      'save ${s.enabled} ${s.relay.name} ${s.relayUrl ?? '-'} '
      '${s.direct ?? '-'}',
    );
    if (s.relayUrl case final u? when !u.startsWith('http')) {
      throw const SourceException(SourceErrorCode.invalidSettings, 'relay');
    }
    return current = RemoteAccessState(
      enabled: s.enabled,
      relay: s.relay,
      relayUrl: s.relayUrl,
      direct: s.direct,
      nodeId: current.nodeId,
      problem: s.enabled ? null : RemoteProblem.off,
    );
  }

  @override
  Future<RemoteAccessState> check(String sourceId) async {
    calls.add('check');
    return current = onCheck?.call(current) ?? current;
  }
}

Widget _app(RemoteAccessLink link, String lang, FormFactor form) =>
    FormFactorScope(
      formFactor: form,
      child: MaterialApp(
        locale: Locale(lang),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: kLocalizationsDelegates,
        home: Scaffold(
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [ServerRemoteSection(link: link, sourceId: '7')],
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

String _status(WidgetTester t) =>
    t.widget<Text>(_key('server-remote-status')).data!;

const _sizes = {
  FormFactor.phone: Size(390, 844),
  FormFactor.desktop: Size(1280, 900),
  FormFactor.tv: Size(960, 540),
};

void main() {
  setUpAll(loadAppFonts);
  tearDown(() => debugKinolunePlusLaunched = null);

  for (final form in FormFactor.values) {
    for (final lang in ['ru', 'en', 'uk']) {
      testWidgets('${form.name} $lang: off by default, on, relay, status', (
        t,
      ) async {
        final l = lookupAppLocalizations(Locale(lang));
        setSurface(t, _sizes[form]!);
        final link = _Link(
          const RemoteAccessState(problem: RemoteProblem.off, nodeId: 'n'),
        );
        await t.pumpWidget(_app(link, lang, form));
        await settle(t);
        // Off by default: only the switch and the status; opening it at
        // home checks (and so remembers the server).
        expect(find.text(l.serverRemoteTitle), findsOneWidget);
        expect(_status(t), l.serverRemoteStatusOff);
        expect(_key('server-remote-relay'), findsNothing);
        expect(link.calls, ['state 7', 'check']);

        // On: saved, checked; at home the home network wins.
        link.onCheck = (s) => RemoteAccessState(
          enabled: s.enabled,
          relay: s.relay,
          nodeId: 'n',
          route: RemoteRoute.lan,
        );
        await _tap(t, 'server-remote-switch');
        expect(link.calls.sublist(2), ['save true none - -', 'check']);
        expect(_status(t), l.serverRemoteStatusLan);
        expect(_key('server-remote-relay'), findsOneWidget);

        // The server's relay; away from home it goes through it.
        link.onCheck = (s) => RemoteAccessState(
          enabled: true,
          relay: s.relay,
          nodeId: 'n',
          route: RemoteRoute.relay,
          relayed: true,
          maxBitrateKbps: 4000,
        );
        await _tap(t, 'server-remote-relay');
        // Kinolune+ is hidden while the subscription is.
        expect(_key('server-remote-relay-3'), findsNothing);
        expect(find.text(l.serverRemoteRelayPlus), findsNothing);
        await _tap(t, 'server-remote-relay-1');
        expect(link.calls.last, 'check');
        expect(link.current.relay, RemoteRelay.builtin);
        expect(_status(t), l.serverRemoteStatusRelay(4));
        expect(_key('server-remote-relay-url'), findsNothing);

        // Turned off again.
        await _tap(t, 'server-remote-switch');
        expect(_status(t), l.serverRemoteStatusOff);
      });
    }
  }

  testWidgets('own relay: its URL, a bad one is refused', (t) async {
    final l = lookupAppLocalizations(const Locale('ru'));
    setSurface(t, _sizes[FormFactor.phone]!);
    final link = _Link(
      const RemoteAccessState(enabled: true, relay: RemoteRelay.custom),
    );
    await t.pumpWidget(_app(link, 'ru', FormFactor.phone));
    await settle(t);
    await t.enterText(_key('server-remote-relay-url'), 'relay.example');
    await _tap(t, 'server-remote-save');
    expect(find.text(l.serverRemoteInvalid), findsOneWidget);
    await t.enterText(
      _key('server-remote-relay-url'),
      'https://relay.example.org',
    );
    await t.enterText(_key('server-remote-direct'), 'home.example.org');
    await _tap(t, 'server-remote-save');
    expect(_key('server-remote-error'), findsNothing);
    expect(
      link.calls,
      contains('save true custom https://relay.example.org home.example.org'),
    );
  });

  testWidgets('Kinolune+ is a choice once it launches', (t) async {
    debugKinolunePlusLaunched = true;
    final l = lookupAppLocalizations(const Locale('en'));
    setSurface(t, _sizes[FormFactor.desktop]!);
    final link = _Link(const RemoteAccessState(enabled: true, nodeId: 'n'));
    link.onCheck = (s) => RemoteAccessState(
      enabled: true,
      relay: s.relay,
      nodeId: 'n',
      problem: s.relay == RemoteRelay.plus ? RemoteProblem.plusInactive : null,
    );
    await t.pumpWidget(_app(link, 'en', FormFactor.desktop));
    await settle(t);
    await _tap(t, 'server-remote-relay');
    expect(find.text(l.serverRemoteRelayPlus), findsOneWidget);
    await _tap(t, 'server-remote-relay-3');
    // Without the subscription it says so; the free ways stay.
    expect(_status(t), l.serverRemoteProblemPlus);
  });

  test('status lines say why it cannot work', () {
    final l = lookupAppLocalizations(const Locale('ru'));
    String text(RemoteProblem p) => remoteAccessStatusText(
      l,
      RemoteAccessState(enabled: true, problem: p),
    );
    expect(text(RemoteProblem.notLearned), l.serverRemoteProblemNotLearned);
    expect(text(RemoteProblem.serverOff), l.serverRemoteProblemServerOff);
    expect(text(RemoteProblem.noPath), l.serverRemoteProblemNoPath);
    expect(
      text(RemoteProblem.noServerRelay),
      l.serverRemoteProblemNoServerRelay,
    );
    expect(text(RemoteProblem.noTunnel), l.serverRemoteProblemNoTunnel);
    expect(text(RemoteProblem.unreachable), l.serverRemoteProblemUnreachable);
    expect(
      remoteAccessStatusText(
        l,
        const RemoteAccessState(
          enabled: true,
          route: RemoteRoute.relay,
          relayed: false,
        ),
      ),
      l.serverRemoteStatusPunched,
    );
    expect(
      remoteAccessStatusText(
        l,
        const RemoteAccessState(enabled: true, route: RemoteRoute.direct),
      ),
      l.serverRemoteStatusDirect,
    );
    expect(
      remoteAccessStatusText(l, const RemoteAccessState(enabled: true)),
      l.serverRemoteStatusOn,
    );
  });
}
