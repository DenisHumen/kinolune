// SPDX-License-Identifier: MPL-2.0
//
// UI-064: «Аккаунт AniDB» in «Настройки → Сервер → <сервер>» over the own
// server's API (SRV-024, GET/PUT/DELETE /api/v1/anidb). Sign in (the
// password goes to the server, the field is cleared), the account with the
// last run (counts, a pause, an error, unseen corrections), sign out with
// a confirmation; errors: empty fields, a refused request, plain HTTP; a
// server without AniDB says to update it. On phone, desktop and TV, in ru,
// en and uk.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/server_anidb_section.dart';
import 'package:kinolune/sources/server_admin.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

class _Session implements ServerSession {
  _Session({this.state, this.address = 'https://192.168.1.50:8487'});

  @override
  final String address;

  @override
  String get user => 'Denys';

  ServerAnidb? state;
  final calls = <String>[];

  /// The next [setAnidb] fails with this.
  ServerAdminException? fail;

  @override
  Future<ServerAnidb?> anidb() async {
    calls.add('get');
    return state;
  }

  @override
  Future<ServerAnidb> setAnidb({
    required String username,
    required String password,
  }) async {
    calls.add('set $username ${password.length}');
    if (fail case final e?) {
      fail = null;
      throw e;
    }
    return state = ServerAnidb(
      enabled: true,
      username: username,
      lastRun: const ServerAnidbRun(),
    );
  }

  @override
  Future<void> removeAnidb() async {
    calls.add('remove');
    state = const ServerAnidb();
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
            children: [ServerAnidbSection(session: session)],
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

void main() {
  setUpAll(loadAppFonts);

  for (final form in FormFactor.values) {
    for (final lang in ['ru', 'en', 'uk']) {
      testWidgets('${form.name} $lang: sign in, the account, sign out', (
        t,
      ) async {
        final l = lookupAppLocalizations(Locale(lang));
        setSurface(t, _sizes[form]!);
        final s = _Session(state: const ServerAnidb());
        await t.pumpWidget(_app(s, lang, form));
        await settle(t);
        expect(find.text(l.ui064AnidbTitle), findsOneWidget);
        expect(find.text(l.ui064AnidbBody), findsOneWidget);
        expect(_key('server-anidb-https-only'), findsNothing);

        // Empty fields: said so, nothing sent.
        await _tap(t, 'server-anidb-sign-in');
        expect(find.text(l.ui064AnidbEmpty), findsOneWidget);
        expect(s.calls, ['get']);

        await t.enterText(_key('server-anidb-user'), ' neko ');
        await t.enterText(_key('server-anidb-password'), 'secret');
        await _tap(t, 'server-anidb-sign-in');
        expect(s.calls.last, 'set neko 6');
        expect(find.text(l.ui064AnidbSignedIn('neko')), findsOneWidget);
        expect(_key('server-anidb-password'), findsNothing);
        expect(_key('server-anidb-error'), findsNothing);

        await _tap(t, 'server-anidb-sign-out');
        expect(find.text(l.ui064AnidbSignOutConfirm), findsOneWidget);
        await _tap(t, 'server-anidb-sign-out-confirm');
        expect(s.calls.last, 'remove');
        expect(_key('server-anidb-user'), findsOneWidget);
        expect(t.takeException(), isNull);
      });
    }
  }

  for (final lang in ['ru', 'en', 'uk']) {
    testWidgets('$lang: the last run with a pause, an error and unseen '
        'corrections', (t) async {
      final l = lookupAppLocalizations(Locale(lang));
      setSurface(t, const Size(1280, 900));
      final s = _Session(
        state: ServerAnidb(
          enabled: true,
          username: 'neko',
          unseenNotices: 2,
          lastRun: ServerAnidbRun(
            files: 12,
            asked: 10,
            confirmed: 8,
            corrected: 1,
            unknown: 1,
            pausedUntil: DateTime.now().add(const Duration(minutes: 30)),
            error: 'login refused',
          ),
        ),
      );
      await t.pumpWidget(_app(s, lang, FormFactor.desktop));
      await settle(t);
      expect(find.text(l.ui064AnidbSignedIn('neko')), findsOneWidget);
      expect(find.text(l.ui064AnidbRun(12, 8, 1, 1)), findsOneWidget);
      expect(_key('server-anidb-paused'), findsOneWidget);
      expect(find.text(l.ui064AnidbRunError('login refused')), findsOneWidget);
      expect(find.text(l.ui064AnidbNotices(2)), findsOneWidget);
    });
  }

  testWidgets('an account without a run yet says so; an old pause is not '
      'shown', (t) async {
    final l = lookupAppLocalizations(const Locale('ru'));
    setSurface(t, const Size(1280, 900));
    final s = _Session(state: const ServerAnidb(enabled: true, username: 'a'));
    await t.pumpWidget(_app(s, 'ru', FormFactor.desktop));
    await settle(t);
    expect(find.text(l.ui064AnidbNoRun), findsOneWidget);
    final old = _Session(
      state: ServerAnidb(
        enabled: true,
        username: 'a',
        lastRun: ServerAnidbRun(
          pausedUntil: DateTime.now().subtract(const Duration(hours: 1)),
        ),
      ),
    );
    await t.pumpWidget(_app(old, 'ru', FormFactor.desktop));
    await settle(t);
    expect(_key('server-anidb-paused'), findsNothing);
  });

  testWidgets('a refused request: the server error in words', (t) async {
    final l = lookupAppLocalizations(const Locale('en'));
    setSurface(t, const Size(1280, 900));
    final s = _Session(state: const ServerAnidb())
      ..fail = const ServerAdminException(
        ServerErrorCode.forbidden,
        'the AniDB password travels only over HTTPS',
      );
    await t.pumpWidget(_app(s, 'en', FormFactor.desktop));
    await settle(t);
    await t.enterText(_key('server-anidb-user'), 'neko');
    await t.enterText(_key('server-anidb-password'), 'secret');
    await _tap(t, 'server-anidb-sign-in');
    expect(find.text(l.ui064AnidbHttpsOnly), findsOneWidget);
    // The fields stay for another try.
    expect(_key('server-anidb-user'), findsOneWidget);

    s.fail = const ServerAdminException(ServerErrorCode.network);
    await _tap(t, 'server-anidb-sign-in');
    expect(find.text(l.serverSetupErrorNetwork), findsOneWidget);
  });

  testWidgets('plain HTTP to another machine: the password is not asked', (
    t,
  ) async {
    final l = lookupAppLocalizations(const Locale('uk'));
    setSurface(t, const Size(1280, 900));
    final s = _Session(
      state: const ServerAnidb(),
      address: 'http://192.168.1.50:8487',
    );
    await t.pumpWidget(_app(s, 'uk', FormFactor.desktop));
    await settle(t);
    expect(find.text(l.ui064AnidbHttpsOnly), findsOneWidget);
    await t.tap(_key('server-anidb-sign-in'));
    await settle(t, 4);
    expect(s.calls, ['get']);
    expect(anidbNeedsHttps('http://127.0.0.1:8487'), isFalse);
    expect(anidbNeedsHttps('http://[::1]:8487'), isFalse);
    expect(anidbNeedsHttps('https://nas.local:8487'), isFalse);
    expect(anidbNeedsHttps('http://nas.local:8487'), isTrue);
  });

  testWidgets('a server without AniDB says to update it', (t) async {
    final l = lookupAppLocalizations(const Locale('ru'));
    setSurface(t, const Size(1280, 900));
    final s = _Session();
    await t.pumpWidget(_app(s, 'ru', FormFactor.desktop));
    await settle(t);
    expect(find.text(l.ui064AnidbUnsupported), findsOneWidget);
    expect(_key('server-anidb-user'), findsNothing);
  });
}
