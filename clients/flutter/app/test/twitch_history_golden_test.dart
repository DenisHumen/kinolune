// SPDX-License-Identifier: MPL-2.0
//
// Golden images of the history of Twitch chat (TWI-053) in the whole app, in
// Russian, on a phone, a computer and a TV: the people, a search, a
// conversation, the settings and a history that is still empty. All names
// and lines are made up. Drawn on Linux only: tools/qa/goldens/run.sh.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_twitch_history.dart';
import 'package:kinolune/features/twitch/history/history_page.dart';
import 'package:kinolune/features/twitch/history/history_settings_page.dart';
import 'package:kinolune/features/twitch/history/history_talk.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart' show Section;
import 'package:material_ui/material_ui.dart';
import 'package:pa_core/pa_core.dart';

import 'support/test_app.dart';

FakeTwitchHistory _history() {
  final h = FakeTwitchHistory(
    sync: true,
    bytes: 12 * 1000 * 1000,
    recentBytes: 38 * 1000 * 1000,
    cloud: CoreHistorySync(
      enabled: true,
      readOnly: false,
      holds: true,
      deleting: false,
      lastMs: demoNow
          .subtract(const Duration(minutes: 4))
          .millisecondsSinceEpoch,
    ),
  );
  void say(
    String person,
    String text,
    Duration ago, {
    bool own = false,
    String channel = 'pixelheron',
    String? to,
  }) => h.add(
    person,
    text,
    at: demoNow.subtract(ago),
    own: own,
    channel: channel,
    replyText: to,
  );

  say(
    'copper_finch',
    '@you спасибо за подсказку про мост',
    const Duration(days: 16),
    channel: 'lunaforge',
  );
  say(
    'moss_lantern',
    '@you ты прошёл уровень с маяком?',
    const Duration(days: 9, hours: 1),
  );
  say(
    'moss_lantern',
    'вчера ночью, на мост ушёл целый час',
    const Duration(days: 9, minutes: 58),
    own: true,
    to: 'ты прошёл уровень с маяком?',
  );
  say(
    'moss_lantern',
    '@you там за маяком есть короткая дорога, её легко пропустить',
    const Duration(days: 9, minutes: 55),
  );
  say(
    'quiet_comet',
    '@you а что это за клавиатура?',
    const Duration(days: 2),
    channel: 'lunaforge',
  );
  say(
    'quiet_comet',
    'старая, я поменял только переключатели',
    const Duration(days: 1, hours: 23, minutes: 59),
    own: true,
    channel: 'lunaforge',
    to: 'а что это за клавиатура?',
  );
  say('moss_lantern', '@you завтра в то же время?', const Duration(hours: 5));
  say(
    'moss_lantern',
    'да, сразу после эфира',
    const Duration(hours: 4, minutes: 58),
    own: true,
    to: 'завтра в то же время?',
  );
  h.recent = [
    FakeTwitchHistory().add(
      'tin_whistle',
      'какой красивый маяк',
      at: demoNow.subtract(const Duration(hours: 3)),
    ),
  ];
  return h;
}

void main() {
  setUpAll(loadAppFonts);

  for (final (device, ff, size) in [
    ('phone', FormFactor.phone, const Size(390, 844)),
    ('desktop', FormFactor.desktop, const Size(1280, 800)),
    ('tv', FormFactor.tv, const Size(960, 540)),
  ]) {
    for (final page in ['people', 'search', 'talk', 'settings', 'empty']) {
      testWidgets('history: $page on $device', (t) async {
        setSurface(t, size);
        final services = await demoServices(
          twitchHistory: page == 'empty' ? FakeTwitchHistory() : _history(),
        );
        await services.setLocale(const Locale('ru'));
        await services.setShowTwitch(true);
        await t.pumpWidget(
          testApp(services, formFactor: ff, section: Section.twitch),
        );
        await settle(t);
        final from = t.element(find.byKey(const ValueKey('twitch-tab-home')));
        unawaited(switch (page) {
          'settings' => openTwitchHistorySettings(from),
          'talk' => openTwitchTalk(from, (
            userId: 'u-moss_lantern',
            login: 'moss_lantern',
            name: 'moss_lantern',
          )),
          _ => openTwitchHistory(from),
        });
        await settle(t);
        if (page == 'search') {
          await t.enterText(
            find.descendant(
              of: find.byKey(const ValueKey('twitch-history-search')),
              matching: find.byType(TextField),
            ),
            'маяк',
          );
          await settle(t);
        }
        await expectLater(
          find.byKey(screenshotKey),
          matchesGoldenFile('goldens/twitch_history_${page}_$device.png'),
        );
        await t.pumpWidget(const SizedBox());
        await settle(t, 2);
      });
    }
  }
}
