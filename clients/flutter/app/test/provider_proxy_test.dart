// SPDX-License-Identifier: MPL-2.0
//
// SUB-014: metadata through Kinolune+ — who may turn it on, when the core
// gets a token, and the sentence in Settings.
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/plus/provider_proxy.dart';
import 'package:kinolune/plus/provider_proxy_tile.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:material_ui/material_ui.dart';

class _Core implements ProviderProxyLink {
  final sets = <bool>[];
  Future<ProviderProxyAccess?> Function(bool)? access;
  ProviderProxyStatus now = const ProviderProxyStatus();

  @override
  Future<void> connect(
    Future<ProviderProxyAccess?> Function(bool) access,
  ) async => this.access = access;

  @override
  void set({required bool enabled}) => sets.add(enabled);

  @override
  ProviderProxyStatus status() => now;
}

class _Account extends ChangeNotifier {
  void changed() => notifyListeners();
}

void main() {
  late _Core core;
  late MemoryPreferences preferences;
  late _Account account;
  String? id;
  late bool plus;
  late int dropped;
  Object? fail;

  setUp(() {
    core = _Core();
    preferences = MemoryPreferences();
    account = _Account();
    id = 'acc';
    plus = true;
    dropped = 0;
    fail = null;
  });

  ProviderProxyController controller() => ProviderProxyController(
    link: core,
    preferences: preferences,
    accountId: () => id,
    token: () async {
      if (fail case final Object e) throw e;
      return 'tok';
    },
    dropToken: () => dropped++,
    baseUrl: () => Uri.parse('https://api.example.test/'),
    allowed: () => plus,
    account: account,
  );

  test('off until the user turns it on, and then remembered', () async {
    final c = controller();
    await c.start();
    expect(c.enabled, isFalse);
    expect(core.sets, [false]);
    expect(await core.access!(false), isNull, reason: 'no token while off');
    await c.setEnabled(true);
    expect(core.sets, [false, true]);
    final a = await core.access!(false);
    expect((a?.accountId, a?.token), ('acc', 'tok'));
    c.dispose();

    core = _Core();
    final again = controller();
    await again.start();
    expect(again.enabled, isTrue);
    expect(core.sets, [true]);
    await again.setEnabled(false);
    expect(preferences.values, isEmpty);
  });

  test('without an account or Kinolune+ nothing is given out', () async {
    final c = controller();
    await c.start();
    await c.setEnabled(true);
    plus = false;
    account.changed();
    expect(c.offered, isFalse);
    expect(core.sets.last, isFalse);
    expect(await core.access!(false), isNull);
    // Bought again: the choice of the user still stands.
    plus = true;
    account.changed();
    expect(core.sets.last, isTrue);
    id = null;
    account.changed();
    expect(core.sets.last, isFalse);
    expect(await core.access!(false), isNull);
    // Another account is told to the core, which forgets the old token.
    id = 'one';
    account.changed();
    final before = core.sets.length;
    id = 'two';
    account.changed();
    expect(core.sets.length, before + 1);
    // What changes nothing here does not disturb it.
    account.changed();
    expect(core.sets.length, before + 1);
  });

  test('a refused token is dropped, a refused account is nobody', () async {
    final c = controller();
    await c.start();
    await c.setEnabled(true);
    await core.access!(true);
    expect(dropped, 1);
    fail = const AccountException('plus_required');
    expect(await core.access!(false), isNull);
  });

  Future<void> show(
    WidgetTester t,
    ProviderProxyController c, [
    Locale locale = const Locale('en'),
  ]) => t.pumpWidget(
    MaterialApp(
      key: ValueKey(locale),
      locale: locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: kLocalizationsDelegates,
      home: Scaffold(body: ProviderProxyTile(controller: c)),
    ),
  );

  testWidgets('the tile says in one sentence how it does', (t) async {
    final c = controller();
    await c.start();
    await show(t, c);
    expect(find.textContaining('without your own keys'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('settings-provider-proxy')));
    await t.pump();
    expect(c.enabled, isTrue);
    expect(find.textContaining('always comes first'), findsOneWidget);

    // The core met trouble: the open page follows.
    core.now = ProviderProxyStatus(
      trouble: ProviderProxyTrouble.quota,
      until: DateTime(2026, 12, 25, 3),
    );
    await t.pump(const Duration(seconds: 5));
    expect(
      find.textContaining('limit is used up until 3:00 AM'),
      findsOneWidget,
    );
    core.now = const ProviderProxyStatus(trouble: ProviderProxyTrouble.down);
    await t.pump(const Duration(seconds: 5));
    expect(find.textContaining('is not answering now'), findsOneWidget);
    await show(t, c, const Locale('ru'));
    await t.pump();
    expect(find.textContaining('сейчас не отвечает'), findsOneWidget);
    await show(t, c, const Locale('uk'));
    await t.pump();
    expect(find.textContaining('зараз не відповідає'), findsOneWidget);
  });

  testWidgets('nothing is shown without Kinolune+', (t) async {
    plus = false;
    final c = controller();
    await c.start();
    await show(t, c);
    expect(find.byKey(const ValueKey('settings-provider-proxy')), findsNothing);
    expect(find.textContaining('Kinolune+'), findsNothing);
  });
}
