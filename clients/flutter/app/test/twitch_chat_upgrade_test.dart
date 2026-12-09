// SPDX-License-Identifier: MPL-2.0
//
// BUG-108: one Twitch sign-in is enough for chat. A sign-in made with the
// chat permission opens the chat ready to write, no second authorisation;
// an account signed in before (without `user:write:chat`) is offered the
// upgrade once per device, never on a TV, and never again after any
// answer. All names are made up; no core, no network.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_twitch.dart';
import 'package:kinolune/features/twitch/chat/chat_host.dart';
import 'package:kinolune/features/twitch/chat/chat_model.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

final en = lookupAppLocalizations(const Locale('en'));

ManualChatFeed _feed({required bool canSend}) => ManualChatFeed(
  channel: 'river_stream',
  canSend: canSend,
  ownLogin: 'moon_watcher',
);

Future<AppServices> _services() async =>
    demoServices(twitch: FakeTwitchBackend.demo(now: demoNow));

Future<void> _pump(
  WidgetTester t,
  AppServices services,
  ChatFeed feed, {
  FormFactor ff = FormFactor.phone,
}) async {
  setSurface(
    t,
    ff == FormFactor.phone ? const Size(390, 844) : const Size(1280, 800),
  );
  await t.pumpWidget(
    Services(
      services: services,
      child: FormFactorScope(
        formFactor: ff,
        child: MaterialApp(
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: kLocalizationsDelegates,
          theme: buildKinoluneTheme(ff),
          home: Scaffold(
            body: TwitchAppChatPanel(feed: feed, onReopen: () {}),
          ),
        ),
      ),
    ),
  );
  await settle(t);
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

final _offer = find.byKey(const ValueKey('twitch-chat-upgrade-dialog'));

void main() {
  setUpAll(loadAppFonts);

  for (final ff in [FormFactor.phone, FormFactor.desktop]) {
    testWidgets('one sign-in: chat is ready to write (${ff.name})', (
      t,
    ) async {
      final services = await _services();
      await _pump(t, services, _feed(canSend: true), ff: ff);
      expect(find.byKey(const ValueKey('twitch-chat-input')), findsOne);
      expect(find.text(en.twitchChatAllowSending), findsNothing);
      expect(_offer, findsNothing);
      await _close(t);
    });
  }

  testWidgets('an older sign-in is offered the upgrade once', (t) async {
    final services = await _services();
    await _pump(t, services, _feed(canSend: false));
    expect(_offer, findsOne);
    expect(find.text(en.twitchChatUpgradeTitle), findsOne);
    await t.tap(find.byKey(const ValueKey('twitch-chat-upgrade-later')));
    await settle(t);
    expect(_offer, findsNothing);
    expect(
      await services.preferences.read(Preferences.twitchChatUpgradeOffered),
      'true',
    );
    // The quiet way stays in the input.
    expect(find.text(en.twitchChatAllowSending), findsOne);
    // Opening the chat again: no second offer.
    await _close(t);
    await _pump(t, services, _feed(canSend: false));
    expect(_offer, findsNothing);
    await _close(t);
  });

  testWidgets('«Allow» starts the chat sign-in', (t) async {
    final services = await _services();
    await _pump(t, services, _feed(canSend: false), ff: FormFactor.desktop);
    await t.tap(find.byKey(const ValueKey('twitch-chat-upgrade-allow')));
    await settle(t);
    // The Device Code sign-in opens with its code.
    expect(find.textContaining('KTWQ'), findsWidgets);
    await _close(t);
  });

  testWidgets('no offer on a TV (reading only)', (t) async {
    final services = await _services();
    await _pump(t, services, _feed(canSend: false), ff: FormFactor.tv);
    expect(_offer, findsNothing);
    expect(
      await services.preferences.read(Preferences.twitchChatUpgradeOffered),
      isNull,
    );
    await _close(t);
  });
}
