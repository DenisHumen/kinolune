// SPDX-License-Identifier: MPL-2.0
//
// BUG-349: our relay is used up for the month (`429 relay_limit_reached`,
// `503 relay_full`). The app says what happened and until when, does not
// ask without end, and everything else keeps working.
//   flutter test test/relay_refusal_test.dart

import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/screens/server_remote_section.dart';
import 'package:kinolune/sources/availability.dart';
import 'package:kinolune/sources/plus_relay.dart';
import 'package:kinolune/sources/remote_access.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/sources/source_text.dart';
import 'package:kinolune/widgets/availability_status.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_core/pa_core.dart';

import 'support/test_app.dart';

final _reset = DateTime(2027, 1, 1, 2);

final _limit = RelayRefusal(
  RelayRefusalReason.limitReached,
  usedBytes: 7100000000,
  limitBytes: 7000000000,
  resetsAt: _reset,
);
final _full = RelayRefusal(RelayRefusalReason.full, resetsAt: _reset);

/// The core with a fake backend behind it.
class _Core implements CoreSources {
  CorePlusRelayRefusal? refused;

  @override
  Future<CorePlusRelayGrant> kinolunePlusRelayGrant({
    required String baseUrl,
    required String accountId,
    required String serviceToken,
  }) async => CorePlusRelayGrant(
    device: 'aa',
    servers: 1,
    refused: refused,
    told: 0,
    waiting: 0,
  );

  @override
  Object? noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Link implements RemoteAccessLink {
  _Link(this.current);

  RemoteAccessState current;

  @override
  Future<RemoteAccessState> state(String sourceId) async => current;

  @override
  Future<RemoteAccessState> check(String sourceId) async => current;

  @override
  Future<RemoteAccessState> save(String sourceId, RemoteAccessSettings s) =>
      throw UnimplementedError();
}

void main() {
  setUpAll(() async {
    await loadAppFonts();
    await initializeDateFormatting();
  });
  setUp(() => relayRefusal.value = null);
  tearDown(() => relayRefusal.value = null);

  const langs = ['en', 'ru', 'uk'];
  AppLocalizations l10n(String lang) => lookupAppLocalizations(Locale(lang));

  group('the words', () {
    test('usage, limit and date come from the answer', () {
      expect(
        relayRefusalText(l10n('en'), _limit),
        allOf(contains('7.1 GB'), contains('7.0 GB'), contains('January 1')),
      );
      expect(
        relayRefusalText(l10n('ru'), _limit),
        allOf(contains('7,1'), contains('7,0'), contains('1 января, 02:00')),
      );
      expect(
        relayRefusalText(l10n('uk'), _limit),
        allOf(contains('7,1'), contains('7,0'), contains('1 січня, 02:00')),
      );
    });

    for (final lang in langs) {
      test('$lang: both refusals, also without a date', () {
        final l = l10n(lang);
        for (final r in [_limit, _full]) {
          final text = relayRefusalText(l, r);
          expect(text, contains('Kinolune+'));
          expect(text, endsWith(l.serverRemoteRelayRefusedStillWorks));
          expect(text, isNot(contains('relay_')));
        }
        expect(relayRefusalText(l, _full), isNot(relayRefusalText(l, _limit)));
        expect(
          relayRefusalText(
            l,
            const RelayRefusal(RelayRefusalReason.limitReached),
          ),
          '${l.serverRemoteRelayUsedUp} ${l.serverRemoteRelayRefusedStillWorks}',
        );
        expect(
          relayRefusalText(l, const RelayRefusal(RelayRefusalReason.full)),
          '${l.serverRemoteRelayFull} ${l.serverRemoteRelayRefusedStillWorks}',
        );
      });

      test('$lang: an error of the source and the banner say it too', () {
        final l = l10n(lang);
        relayRefusal.value = _limit;
        // As the core says it: the other ways that failed come first.
        const error =
            'source unavailable: the server cannot be reached: server '
            'unreachable: lan: timed out; direct: connection refused; '
            'our_relay: relay_limit_reached';
        final code = classifySourceMessage(error);
        expect(code, SourceErrorCode.relayLimitReached);
        expect(sourceErrorText(l, code), relayRefusalText(l, _limit));
        const target = TargetAvailability(
          id: 'source:7',
          kind: 'kinolune',
          name: 'Home',
          status: Availability.unavailable,
          reason: error,
        );
        final reason = availabilityReason(target)!;
        expect(reason, AvailabilityReason.relayLimitReached);
        expect(availabilityReasonText(l, reason), relayRefusalText(l, _limit));
        expect(availabilityFix(target), AvailabilityFix.retry);
        // The other refusal does not borrow these numbers.
        final full = classifySourceMessage(
          error.replaceFirst('relay_limit_reached', 'relay_full'),
        );
        expect(full, SourceErrorCode.relayFull);
        expect(
          sourceErrorText(l, full),
          '${l.serverRemoteRelayFull} ${l.serverRemoteRelayRefusedStillWorks}',
        );
      });
    }
  });

  group('the core', () {
    Future<Object?> grant(_Core core) async {
      try {
        await CoreRemoteAccessLink(core).grantPlusRelay(
          baseUrl: Uri.parse('https://api.example.test/'),
          accountId: 'acc',
          serviceToken: 'tok',
        );
        return null;
      } on PlusRelayException catch (e) {
        return e;
      }
    }

    test('both refusals arrive with usage and date', () async {
      final core = _Core()
        ..refused = CorePlusRelayRefusal(
          reason: 'relay_limit_reached',
          usedBytes: 71,
          limitBytes: 70,
          resetsMs: _reset.millisecondsSinceEpoch,
        );
      final limit = await grant(core) as PlusRelayException;
      expect(limit.code, 'relay_limit_reached');
      expect(limit.refusal?.usedBytes, 71);
      expect(limit.refusal?.limitBytes, 70);
      expect(limit.refusal?.resetsAt, _reset);
      core.refused = const CorePlusRelayRefusal(reason: 'relay_full');
      final full = await grant(core) as PlusRelayException;
      expect(full.refusal?.reason, RelayRefusalReason.full);
      expect(full.refusal?.resetsAt, isNull);
      core.refused = null;
      expect(await grant(core), isNull);
    });
  });

  group('when the backend is asked', () {
    late DateTime now;
    late int asked;
    RelayRefusal? refusal;
    var account = 'acc';

    PlusRelayController controller() => PlusRelayController(
      grant:
          ({
            required Uri baseUrl,
            required String accountId,
            required String serviceToken,
          }) async {
            asked++;
            if (refusal case final r?) throw PlusRelayException.refused(r);
            return const PlusRelayGrant(device: 'aa', servers: 1);
          },
      accountId: () => account,
      relayToken: () async => 'tok',
      baseUrl: () => Uri.parse('https://api.example.test'),
      allowed: () => true,
      now: () => now,
    );

    setUp(() {
      now = DateTime(2026, 12, 25, 10);
      asked = 0;
      refusal = _limit;
      account = 'acc';
    });

    testWidgets('twice a day while it is used up, not at every return', (
      t,
    ) async {
      final c = controller()..start();
      await c.grantNow();
      expect(c.blocked, 'relay_limit_reached');
      expect(relayRefusal.value, _limit);
      for (var i = 0; i < 20; i++) {
        c.onResume();
        await t.pump();
      }
      expect(asked, 1);
      // Days before the date a raised limit is noticed.
      now = now.add(const Duration(hours: 12));
      refusal = null;
      await t.pump(const Duration(hours: 12));
      expect(asked, 2);
      expect(relayRefusal.value, isNull);
      expect(c.blocked, isNull);
      c.dispose();
    });

    testWidgets('at the date it works again by itself', (t) async {
      now = _reset.subtract(const Duration(hours: 1));
      final c = controller();
      await c.grantNow();
      expect(relayRefusal.value, _limit);
      now = _reset;
      refusal = null;
      await t.pump(const Duration(hours: 1));
      expect(asked, 2);
      expect(relayRefusal.value, isNull);
      c.dispose();
    });

    testWidgets('a date in the past does not make it ask all the time', (
      t,
    ) async {
      now = _reset.add(const Duration(days: 1));
      final c = controller();
      await c.grantNow();
      await t.pump(const Duration(minutes: 4));
      expect(asked, 1);
      c.dispose();
    });

    testWidgets('another account has its own month', (t) async {
      final c = controller();
      await c.grantNow();
      account = 'other';
      refusal = null;
      await c.grantNow();
      expect(asked, 2);
      expect(relayRefusal.value, isNull);
      c.dispose();
    });

    testWidgets('a refusal of the relay itself asks for the date once', (
      t,
    ) async {
      final c = controller();
      // The backend does not say no (the limit was just raised).
      refusal = null;
      await c.askWhy();
      await c.askWhy();
      expect(asked, 1);
      now = now.add(const Duration(minutes: 6));
      refusal = _full;
      await c.askWhy();
      await c.askWhy();
      expect(asked, 2);
      expect(relayRefusal.value, _full);
      c.dispose();
    });
  });

  group('the settings of the server', () {
    const refusedKey = ValueKey('server-remote-relay-refused');

    Future<void> open(WidgetTester t, String lang, RemoteAccessState s) async {
      setSurface(t, const Size(390, 844));
      await t.pumpWidget(
        MaterialApp(
          locale: Locale(lang),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: kLocalizationsDelegates,
          home: Scaffold(
            body: ListView(
              children: [ServerRemoteSection(link: _Link(s), sourceId: '7')],
            ),
          ),
        ),
      );
      await settle(t);
    }

    String status(WidgetTester t) => t
        .widget<Text>(find.byKey(const ValueKey('server-remote-status')))
        .data!;

    for (final lang in langs) {
      testWidgets('$lang: away, the status says it with the date', (t) async {
        final l = l10n(lang);
        await open(
          t,
          lang,
          const RemoteAccessState(
            enabled: true,
            relay: RemoteRelay.plus,
            nodeId: 'n',
            problem: RemoteProblem.relayLimitReached,
          ),
        );
        expect(
          status(t),
          '${l.serverRemoteRelayUsedUp} ${l.serverRemoteRelayRefusedStillWorks}',
        );
        // The backend answers after the check: the date appears by itself.
        relayRefusal.value = _limit;
        await settle(t);
        expect(status(t), relayRefusalText(l, _limit));
        // Said once.
        expect(find.byKey(refusedKey), findsNothing);
        expect(t.takeException(), isNull);
      });

      testWidgets('$lang: at home, it stands under the choice', (t) async {
        final l = l10n(lang);
        relayRefusal.value = _full;
        await open(
          t,
          lang,
          const RemoteAccessState(
            enabled: true,
            relay: RemoteRelay.plus,
            nodeId: 'n',
            route: RemoteRoute.lan,
          ),
        );
        expect(status(t), l.serverRemoteStatusLan);
        expect(
          t.widget<Text>(find.byKey(refusedKey)).data,
          relayRefusalText(l, _full),
        );
        relayRefusal.value = null;
        await settle(t);
        expect(find.byKey(refusedKey), findsNothing);
      });
    }

    testWidgets('another relay is not blamed', (t) async {
      relayRefusal.value = _limit;
      await open(
        t,
        'en',
        const RemoteAccessState(
          enabled: true,
          relay: RemoteRelay.builtin,
          nodeId: 'n',
        ),
      );
      expect(find.byKey(refusedKey), findsNothing);
    });
  });

  test('the codes of the core', () {
    expect(
      RemoteProblem.parse('relay_limit_reached'),
      RemoteProblem.relayLimitReached,
    );
    expect(RemoteProblem.parse('relay_full'), RemoteProblem.relayFull);
    expect(RemoteProblem.parse('unreachable'), RemoteProblem.unreachable);
  });
}
