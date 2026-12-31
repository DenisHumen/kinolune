// SPDX-License-Identifier: MPL-2.0
//
// SRV-013, SRV-029: «Доступ вне дома» under «Дополнительно» of a server.
// Turning it on saves and checks; the way (by itself, no relay, the
// server's relay, the user's own with its URL; Kinolune+ by name only once
// it is on sale); clear status lines: at home, directly, through a relay
// with the quality cap, and why it cannot work. The owner's answers go to
// the server too, its config file wins. On phone, desktop and TV, in ru,
// en and uk.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/plus/plus_availability.dart';
import 'package:kinolune/screens/server_remote_section.dart';
import 'package:kinolune/sources/plus_relay.dart' show relayRuns;
import 'package:kinolune/sources/remote_access.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/widgets/kinolune_plus.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

class _Link extends RemoteAccessLink {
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
    final auto = s.relay == RemoteRelay.automatic;
    return current = RemoteAccessState(
      enabled: s.enabled,
      automatic: auto && s.enabled,
      relay: auto ? RemoteRelay.plus : s.relay,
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

  /// What the server itself has; null: not the owner.
  ServerRemote? own;

  @override
  Future<ServerRemote?> server(String sourceId) async => own;

  @override
  Future<ServerRemote?> saveServer(
    String sourceId, {
    bool? enabled,
    RemoteRelay? relay,
    String? relayUrl,
  }) async {
    calls.add('server ${enabled ?? '-'} ${relay?.name ?? '-'}');
    return own;
  }
}

Widget _app(
  RemoteAccessLink link,
  String lang,
  FormFactor form, {
  bool more = false,
}) => FormFactorScope(
  formFactor: form,
  child: MaterialApp(
    locale: Locale(lang),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: kLocalizationsDelegates,
    home: Scaffold(
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          more
              ? ServerMore(link: link, sourceId: '7')
              : ServerRemoteSection(link: link, sourceId: '7'),
        ],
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
  setUp(() => plusAvailability.relayOn = true);
  tearDown(() {
    debugKinolunePlusLaunched = null;
    plusAvailability.relayOn = false;
    relayRuns.value = null;
  });

  testWidgets('off here and still on at the server: said', (t) async {
    final l = lookupAppLocalizations(const Locale('ru'));
    setSurface(t, const Size(390, 844));
    for (final (own, off, said) in [
      (null, false, true),
      (const ServerRemote(enabled: true), false, true),
      (const ServerRemote(enabled: false), false, false),
      (const ServerRemote(enabled: true, enabledInConfig: true), false, false),
      (null, true, false),
    ]) {
      final link = _Link(
        RemoteAccessState(problem: RemoteProblem.off, serverOff: off),
      )..own = own;
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(_app(link, 'ru', FormFactor.phone));
      await settle(t);
      expect(
        find.text(l.serverRemoteStillOn),
        said ? findsOneWidget : findsNothing,
      );
    }
  });

  testWidgets('whose Kinolune+ keeps the server on our relay', (t) async {
    final l = lookupAppLocalizations(const Locale('ru'));
    final link = _Link(
      const RemoteAccessState(enabled: true, relay: RemoteRelay.plus),
    )..own = const ServerRemote(enabled: true, plusUsers: ['Guest']);
    await t.pumpWidget(_app(link, 'ru', FormFactor.phone));
    await settle(t);
    expect(find.text(l.serverRemotePlusUsers('Guest')), findsOneWidget);
  });

  for (final form in FormFactor.values) {
    for (final lang in ['ru', 'en', 'uk']) {
      testWidgets('${form.name} $lang: off, on again, relay, status', (
        t,
      ) async {
        final l = lookupAppLocalizations(Locale(lang));
        setSurface(t, _sizes[form]!);
        final link = _Link(
          const RemoteAccessState(problem: RemoteProblem.off, nodeId: 'n'),
        );
        await t.pumpWidget(_app(link, lang, form));
        await settle(t);
        // Off: only the switch and the status; opening it at home checks
        // (and so remembers the server).
        expect(find.text(l.serverRemoteTitle), findsOneWidget);
        expect(_status(t), l.serverRemoteStatusOff);
        expect(_key('server-remote-relay'), findsNothing);
        expect(link.calls, ['state 7', 'check']);

        // On: saved, checked; at home the home network wins.
        link.onCheck = (s) => RemoteAccessState(
          enabled: s.enabled,
          automatic: s.automatic,
          relay: s.relay,
          nodeId: 'n',
          route: RemoteRoute.lan,
        );
        await _tap(t, 'server-remote-switch');
        expect(link.calls.sublist(2), ['save true automatic - -', 'check']);
        expect(_status(t), l.serverRemoteStatusLan);
        expect(_key('server-remote-relay'), findsOneWidget);
        expect(find.text(l.serverRemoteRelayAuto), findsOneWidget);
        // What our relay sees is said beside it.
        expect(find.text(l.serverRemotePrivacy), findsOneWidget);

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
        expect(_key('server-remote-relay-4'), findsNothing);
        expect(find.text(l.serverRemoteRelayPlus), findsNothing);
        await _tap(t, 'server-remote-relay-2');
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
    await _tap(t, 'server-remote-relay-4');
    // Without the subscription it says so; the free ways stay.
    expect(_status(t), l.serverRemoteProblemPlus);
  });

  for (final form in FormFactor.values) {
    testWidgets('«Дополнительно» is closed: ${form.name}', (t) async {
      final l = lookupAppLocalizations(const Locale('ru'));
      setSurface(t, _sizes[form]!);
      final link = _Link(
        const RemoteAccessState(
          enabled: true,
          automatic: true,
          relay: RemoteRelay.plus,
        ),
      );
      await t.pumpWidget(_app(link, 'ru', form, more: true));
      await settle(t);
      expect(find.text(l.serverMore), findsOneWidget);
      expect(find.text(l.serverMoreDetail), findsOneWidget);
      // Closed it asks nothing.
      expect(link.calls, isEmpty);
      await _tap(t, 'server-more');
      expect(find.text(l.serverRemoteTitle), findsOneWidget);
    });
  }

  group('the owner', () {
    const automatic = RemoteAccessState(
      enabled: true,
      automatic: true,
      relay: RemoteRelay.plus,
      nodeId: 'n',
    );
    Future<_Link> open(
      WidgetTester t,
      ServerRemote? own, [
      RemoteAccessState s = automatic,
    ]) async {
      setSurface(t, _sizes[FormFactor.desktop]!);
      final link = _Link(s)..own = own;
      await t.pumpWidget(_app(link, 'ru', FormFactor.desktop));
      await settle(t);
      link.calls.clear();
      return link;
    }

    final l = lookupAppLocalizations(const Locale('ru'));

    testWidgets('off and on go to the server too', (t) async {
      final link = await open(t, const ServerRemote(enabled: true));
      await _tap(t, 'server-remote-switch');
      expect(link.calls, ['save false automatic - -', 'server false -']);
      link.calls.clear();
      await _tap(t, 'server-remote-switch');
      expect(link.calls, containsAll(['server true automatic']));
      expect(link.current.automatic, isTrue);
    });

    testWidgets('another way goes there, an address alone does not', (t) async {
      final link = await open(t, const ServerRemote(enabled: true));
      await _tap(t, 'server-remote-relay');
      // The server has no relay of its own: not a choice.
      expect(find.text(l.serverRemoteRelayBuiltin), findsNothing);
      await _tap(t, 'server-remote-relay-1');
      expect(link.calls, contains('server - none'));
      link.calls.clear();
      await t.enterText(_key('server-remote-direct'), 'home.example.org');
      await _tap(t, 'server-remote-save');
      expect(link.calls.where((c) => c.startsWith('server')), isEmpty);
      // The server answers the home network only: said, or it never works.
      expect(_key('server-remote-direct-lan'), findsOneWidget);
    });

    testWidgets('an address keeps the default', (t) async {
      final link = await open(t, null);
      await t.enterText(_key('server-remote-direct'), 'home.example.org');
      await _tap(t, 'server-remote-save');
      expect(link.calls.first, 'save true automatic - home.example.org');
    });

    testWidgets('«Check» asks about the address just typed', (t) async {
      final link = await open(t, null);
      await t.enterText(_key('server-remote-direct'), 'home.example.org');
      await _tap(t, 'server-remote-check');
      expect(link.calls.first, 'save true automatic - home.example.org');
      expect(link.calls.last, startsWith('check'));
      link.calls.clear();
      await _tap(t, 'server-remote-check');
      expect(link.calls.where((c) => c.startsWith('save')), isEmpty);
    });

    testWidgets('the config file wins and is named', (t) async {
      final link = await open(
        t,
        const ServerRemote(
          enabled: true,
          enabledInConfig: true,
          relayInConfig: true,
        ),
      );
      expect(find.text(l.serverRemoteFromConfig), findsOneWidget);
      await _tap(t, 'server-remote-switch');
      expect(link.calls.where((c) => c.startsWith('server')), isEmpty);
    });
  });

  test('what is said about Kinolune+ follows whether our relay runs', () {
    final l = lookupAppLocalizations(const Locale('ru'));
    String text(RemoteProblem p) =>
        remoteAccessStatusText(l, RemoteAccessState(enabled: true, problem: p));
    expect(text(RemoteProblem.waiting), l.serverRemoteProblemWaiting);
    expect(text(RemoteProblem.plusInactive), l.serverRemoteProblemPlus);
    plusAvailability.relayOn = false;
    expect(text(RemoteProblem.waiting), l.serverRemoteProblemNotReady);
    expect(text(RemoteProblem.plusInactive), l.serverRemoteProblemPlusSoon);
    // The backend knows better than the flag.
    relayRuns.value = true;
    expect(text(RemoteProblem.waiting), l.serverRemoteProblemWaiting);
  });

  test('status lines say why it cannot work', () {
    final l = lookupAppLocalizations(const Locale('ru'));
    String text(RemoteProblem p) =>
        remoteAccessStatusText(l, RemoteAccessState(enabled: true, problem: p));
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
