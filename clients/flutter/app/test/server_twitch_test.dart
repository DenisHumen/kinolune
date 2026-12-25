// SPDX-License-Identifier: MPL-2.0
//
// SRV-016: the own server records Twitch broadcasts by itself. «Запись
// эфиров Twitch» in «Настройки → Сервер → <сервер>»: the server's sign-in
// with a code, its channels, how it keeps them; nothing on a server
// without Twitch. «Записать» on a live screen asks where, signs in as the
// owner and in Twitch on the way (full builds only):
//   flutter test test/server_twitch_test.dart --dart-define=KINOLUNE_FLAVOR=full
//   flutter test test/server_twitch_test.dart --dart-define=KINOLUNE_FLAVOR=store
// Screenshots with KINOLUNE_SCREENSHOTS_DIR set.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/fakes/fake_twitch_archive.dart';
import 'package:kinolune/flavor.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/server_twitch_section.dart';
import 'package:kinolune/screens/twitch/twitch_record_live.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/external_links.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/server_admin.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/twitch/twitch_archive.dart' show TwitchRecordRule;
import 'package:kinolune/widgets/form_window.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

const _address = 'https://192.168.1.50:8487';

/// A server with a made-up Twitch.
class _Session implements ServerSession {
  _Session({this.state = const ServerTwitch(), this.rules = const []});

  ServerTwitch? state;
  List<ServerTwitchRule> rules;
  final calls = <String>[];

  @override
  String get address => _address;

  @override
  String get user => 'Denys';

  @override
  Future<ServerTwitch?> twitch() async => state;

  @override
  Future<ServerTwitchLogin> startTwitchLogin() async {
    calls.add('login');
    final login = ServerTwitchLogin(
      userCode: 'WXYZABCD',
      verificationUri: 'https://www.twitch.tv/activate?device-code=WXYZABCD',
      expiresAt: demoNow.add(const Duration(minutes: 30)),
    );
    state = ServerTwitch(pending: login);
    return login;
  }

  void codeTyped() => state = const ServerTwitch(
    signedIn: true,
    login: 'denys_tv',
    recordingAllowed: true,
  );

  @override
  Future<void> twitchSignOut() async {
    calls.add('logout');
    state = const ServerTwitch();
  }

  @override
  Future<List<ServerTwitchRule>> twitchRules() async => rules;

  @override
  Future<ServerTwitchRule> setTwitchRule(
    String login, {
    TwitchRecordRule? rule,
  }) async {
    calls.add(
      rule == null
          ? 'set $login'
          : 'set $login ${rule.quality} chat:${rule.withChat} '
                'days:${rule.keepDays} last:${rule.keepLast}',
    );
    if (login == 'nobody') {
      throw const ServerAdminException(ServerErrorCode.notFound);
    }
    final saved = ServerTwitchRule(
      login: login,
      displayName: login == 'lunaforge' ? 'LunaForge' : login,
      rule: rule ?? TwitchRecordRule(userId: 'id-$login'),
    );
    rules = [
      for (final r in rules)
        if (r.userId != saved.userId) r,
      saved,
    ];
    return saved;
  }

  @override
  Future<void> removeTwitchRule(String userId) async {
    calls.add('remove $userId');
    rules = [
      for (final r in rules)
        if (r.userId != userId) r,
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Setup implements ServerSetupLink {
  _Setup(this.session);

  final _Session session;

  @override
  Future<ServerSession> signIn({
    required String address,
    String? fingerprint,
    required String name,
    required String password,
  }) async {
    if (password != 'home') {
      throw const ServerAdminException(ServerErrorCode.unauthorized);
    }
    return session;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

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

/// The app with [page] pushed over it.
Future<void> _open(
  WidgetTester t,
  AppServices services,
  Widget page, {
  FormFactor form = FormFactor.desktop,
  String lang = 'ru',
}) async {
  setSurface(t, _sizes[form]!);
  await services.setLocale(Locale(lang));
  await t.pumpWidget(
    testApp(services, section: Section.twitch, formFactor: form),
  );
  await settle(t);
  final nav = t.state<NavigatorState>(find.byType(Navigator).first);
  // Not awaited: the route completes when popped.
  // ignore: unawaited_futures
  nav.push(MaterialPageRoute<void>(builder: (_) => page));
  await settle(t);
}

Widget _section(ServerSession session) => Scaffold(
  body: ListView(
    padding: const EdgeInsets.all(16),
    children: [ServerTwitchSection(session: session)],
  ),
);

/// Services with the own server «Дом» as a source.
Future<(AppServices, String)> _withServer(
  _Session session,
  FakeTwitchArchive archive,
) async {
  final library = FakeLibrary.demo(scanStepDelay: Duration.zero);
  final manager = FakeSourceManager(library);
  final source = await manager.create(
    const SourceDraft(
      type: SourceType.kinolune,
      name: 'Дом',
      address: _address,
      username: 'Denys',
    ),
  );
  final services = await demoServices(
    library: library,
    sourceManager: (_) => manager,
    twitchArchive: archive,
    serverSetup: _Setup(session),
  );
  return (services, source.id);
}

void main() {
  setUpAll(loadAppFonts);

  test('a login from what people paste', () {
    for (final s in [
      'LunaForge',
      ' @lunaforge ',
      'twitch.tv/lunaforge',
      'https://www.twitch.tv/LunaForge?sr=a',
      'https://m.twitch.tv/lunaforge/videos',
    ]) {
      expect(twitchLoginOf(s), 'lunaforge', reason: s);
    }
    for (final s in ['', '  ', 'луна', 'a b', 'https://www.twitch.tv/']) {
      expect(twitchLoginOf(s), isNull, reason: s);
    }
  });

  for (final form in FormFactor.values) {
    for (final lang in ['ru', 'en', 'uk']) {
      testWidgets('${form.name} $lang: code, a channel, its settings', (
        t,
      ) async {
        final l = lookupAppLocalizations(Locale(lang));
        final opened = <Uri>[];
        final opener = openExternalLink;
        openExternalLink = (u) async {
          opened.add(u);
          return true;
        };
        addTearDown(() => openExternalLink = opener);
        final s = _Session();
        final services = await demoServices();
        await _open(t, services, _section(s), form: form, lang: lang);
        expect(find.text(l.serverTwitchTitle), findsOneWidget);
        expect(_key('server-twitch-channel'), findsNothing);

        await _tap(t, 'server-twitch-sign-in');
        // Every letter on a plate of its own (DSN-054).
        expect(
          t.widget<WaitingCode>(find.byType(WaitingCode)).code,
          'WXYZABCD',
        );
        await capture(t, 'srv-016/code-${form.name}-$lang');
        if (form == FormFactor.tv) {
          expect(_key('server-twitch-open'), findsNothing);
        } else {
          await _tap(t, 'server-twitch-open');
          expect(opened.single.host, 'www.twitch.tv');
        }
        // Not typed yet: the dialog waits; typed: it closes by itself.
        await t.pump(serverTwitchPoll);
        await settle(t);
        expect(_key('server-twitch-sign-in-dialog'), findsOneWidget);
        s.codeTyped();
        await t.pump(serverTwitchPoll);
        await settle(t, 8);
        expect(_key('server-twitch-sign-in-dialog'), findsNothing);
        expect(find.text(l.serverTwitchSignedIn('denys_tv')), findsOneWidget);
        expect(find.text(l.serverTwitchNoChannels), findsOneWidget);
        expect(_key('server-twitch-blocked'), findsNothing);

        // Nothing usable typed; a channel Twitch does not know.
        await _tap(t, 'server-twitch-add');
        expect(find.text(l.serverTwitchAddEmpty), findsOneWidget);
        await t.enterText(_key('server-twitch-channel'), 'nobody');
        await _tap(t, 'server-twitch-add');
        await _tap(t, 'twitch-record-warning-accept');
        expect(find.text(l.serverTwitchNotFound('nobody')), findsOneWidget);

        await t.enterText(
          _key('server-twitch-channel'),
          'https://twitch.tv/LunaForge',
        );
        await _tap(t, 'server-twitch-add');
        expect(s.calls.last, 'set lunaforge');
        expect(_key('server-twitch-error'), findsNothing);
        expect(find.text('LunaForge'), findsOneWidget);
        await capture(t, 'srv-016/section-${form.name}-$lang');

        // Its settings: every change goes to the server with the rest.
        await _tap(t, 'server-twitch-rule-id-lunaforge');
        await _tap(t, 'server-twitch-rule-quality');
        await _tap(t, 'server-twitch-rule-quality-2');
        expect(s.calls.last, 'set lunaforge 720p chat:true days:14 last:10');
        await _tap(t, 'server-twitch-rule-days');
        await _tap(t, 'server-twitch-rule-days-4');
        expect(s.calls.last, 'set lunaforge 720p chat:true days:null last:10');
        await capture(t, 'srv-016/rule-${form.name}-$lang');

        // Removed with «undo».
        await _tap(t, 'server-twitch-rule-remove');
        expect(s.calls.last, 'remove id-lunaforge');
        expect(find.text(l.serverTwitchRemoved('LunaForge')), findsOneWidget);
        expect(_key('server-twitch-rule-id-lunaforge'), findsNothing);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
      });
    }
  }

  testWidgets('sign out keeps the channels; recording not allowed', (t) async {
    final l = lookupAppLocalizations(const Locale('ru'));
    final s = _Session(
      state: const ServerTwitch(signedIn: true, login: 'denys_tv'),
      rules: const [
        ServerTwitchRule(
          login: 'lunaforge',
          displayName: 'LunaForge',
          rule: TwitchRecordRule(userId: '1', enabled: false),
        ),
        // Another profile's rule of the same channel: one row, the one on.
        ServerTwitchRule(
          login: 'lunaforge',
          displayName: 'LunaForge',
          rule: TwitchRecordRule(userId: '1'),
        ),
      ],
    );
    await _open(t, await demoServices(), _section(s));
    expect(find.text(l.serverTwitchBlocked), findsOneWidget);
    expect(find.text('LunaForge'), findsOneWidget);
    expect(find.text(l.twitchRuleOffHint), findsNothing);
    await _tap(t, 'server-twitch-sign-out');
    await _tap(t, 'server-twitch-sign-out-confirm');
    expect(s.calls, ['logout']);
    expect(_key('server-twitch-sign-in'), findsOneWidget);
    expect(find.text('LunaForge'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a failed code gives a new one', (t) async {
    final s = _Session();
    await _open(t, await demoServices(), _section(s));
    await _tap(t, 'server-twitch-sign-in');
    s.state = const ServerTwitch(loginError: 'expired');
    await t.pump(serverTwitchPoll);
    await settle(t);
    expect(_key('server-twitch-sign-in-error'), findsOneWidget);
    await _tap(t, 'server-twitch-again');
    expect(s.calls, ['login', 'login']);
    expect(t.widget<WaitingCode>(find.byType(WaitingCode)).code, 'WXYZABCD');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a server without Twitch', (t) async {
    final l = lookupAppLocalizations(const Locale('ru'));
    for (final (state, text) in [
      (null, null),
      (
        const ServerTwitch(
          available: false,
          unavailableReason: 'not_in_this_build',
        ),
        null,
      ),
      (
        const ServerTwitch(available: false, unavailableReason: 'disabled'),
        l.serverTwitchDisabled,
      ),
      (
        const ServerTwitch(available: false, unavailableReason: 'no_client_id'),
        l.serverTwitchNoClientId,
      ),
    ]) {
      await _open(t, await demoServices(), _section(_Session(state: state)));
      expect(
        _key('server-twitch'),
        text == null ? findsNothing : findsOneWidget,
      );
      if (text != null) expect(find.text(text), findsOneWidget);
      expect(_key('server-twitch-sign-in'), findsNothing);
      await t.pumpWidget(const SizedBox());
    }
  });

  group('Record on a live screen', () {
    const bar = Scaffold(
      body: Center(
        child: TwitchRecordLiveButton(login: 'lunaforge', userId: '7002'),
      ),
    );

    testWidgets('on the server: owner, code, the channel', (t) async {
      final l = lookupAppLocalizations(const Locale('ru'));
      final s = _Session();
      final archive = FakeTwitchArchive();
      final (services, id) = await _withServer(s, archive);
      await _open(t, services, bar, form: FormFactor.phone);
      await _tap(t, 'twitch-record-live');
      expect(find.text(l.twitchRecordWhereTitle), findsOneWidget);
      await capture(t, 'srv-016/where-phone-ru');
      await _tap(t, 'twitch-record-server-$id');
      await _tap(t, 'twitch-record-warning-accept');

      // The owner's password, a wrong one first.
      await t.enterText(_key('server-owner-password'), 'wrong');
      await _tap(t, 'server-owner-sign-in');
      expect(find.text(l.serverSetupErrorSignIn), findsOneWidget);
      await t.enterText(_key('server-owner-password'), 'home');
      await _tap(t, 'server-owner-sign-in');
      expect(t.widget<WaitingCode>(find.byType(WaitingCode)).code, 'WXYZABCD');
      s.codeTyped();
      await t.pump(serverTwitchPoll);
      await settle(t, 8);
      expect(s.calls, ['login', 'set lunaforge']);
      expect(
        find.text(l.twitchRecordOnServerDone('Дом', 'LunaForge')),
        findsOneWidget,
      );
      expect(archive.recordCalls, isEmpty);

      // Again: nothing is asked and the channel keeps its settings.
      await _tap(t, 'twitch-record-live');
      await _tap(t, 'twitch-record-server-$id');
      expect(s.calls, ['login', 'set lunaforge']);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('here, or closed', (t) async {
      final s = _Session();
      final archive = FakeTwitchArchive();
      final (services, _) = await _withServer(s, archive);
      await _open(t, services, bar);
      await _tap(t, 'twitch-record-live');
      await t.tapAt(const Offset(5, 5));
      await settle(t);
      expect(_key('twitch-record-where'), findsNothing);
      expect(archive.recordCalls, isEmpty);
      await _tap(t, 'twitch-record-live');
      await _tap(t, 'twitch-record-here');
      await _tap(t, 'twitch-record-warning-accept');
      expect(archive.recordCalls, hasLength(1));
      expect(s.calls, isEmpty);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('a server that cannot record says so', (t) async {
      final l = lookupAppLocalizations(const Locale('ru'));
      final (services, id) = await _withServer(
        _Session(state: null),
        FakeTwitchArchive(),
      );
      services.serverSessions.keep(_Session(state: null));
      await _open(t, services, bar);
      await _tap(t, 'twitch-record-live');
      await _tap(t, 'twitch-record-server-$id');
      await _tap(t, 'twitch-record-warning-accept');
      expect(find.text(l.serverTwitchUnsupported), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    });
  }, skip: AppFlavor.twitchArchive ? false : 'store build: no button');
}
