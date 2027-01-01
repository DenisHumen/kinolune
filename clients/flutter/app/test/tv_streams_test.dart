// SPDX-License-Identifier: MPL-2.0
//
// DSN-072 (docs/design/tv-mode.md 10.8): Streams on a TV. The first screen
// shows the first shelf whole: the name of the channel stands under every
// card.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/twitch/twitch_widgets.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

void main() {
  setUpAll(loadAppFonts);

  for (final locale in ['en', 'ru', 'uk']) {
    testWidgets('$locale: the names of the first shelf are on the screen', (
      t,
    ) async {
      const size = Size(960, 540);
      setSurface(t, size);
      final services = await twitchServices();
      await services.setLocale(Locale(locale));
      await t.pumpWidget(
        testApp(services, formFactor: FormFactor.tv, section: Section.twitch),
      );
      await settle(t);
      await capture(t, 'tv-streams-$locale');
      final cards = find.byType(TwitchLiveCard);
      expect(cards, findsWidgets);
      final top = t.getTopLeft(cards.first).dy;
      var seen = 0;
      for (final e in cards.evaluate()) {
        final box = e.renderObject! as RenderBox;
        final at = box.localToGlobal(Offset.zero) & box.size;
        if (at.top != top) continue;
        seen++;
        expect(at.bottom, lessThanOrEqualTo(size.height - 8));
      }
      expect(seen, greaterThan(1));
      final watch = find.byKey(const ValueKey('twitch-lead-watch'));
      expect(t.getRect(watch).bottom, lessThan(top));
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }
}
