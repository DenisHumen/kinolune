// SPDX-License-Identifier: MPL-2.0
//
// BUG-292: a message at the bottom stands above the mini player and where it
// always did while nothing plays.
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/integration/player.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

void main() {
  for (final (name, form, size) in [
    ('sidebar', FormFactor.desktop, const Size(1280, 800)),
    ('rail', FormFactor.desktop, const Size(760, 700)),
    ('tablet', FormFactor.phone, const Size(1024, 768)),
    ('phone', FormFactor.phone, const Size(390, 844)),
    ('TV', FormFactor.tv, const Size(960, 540)),
  ]) {
    testWidgets('a message and the mini player: $name', (t) async {
      setSurface(t, size, dpr: form == FormFactor.tv ? 2 : 1);
      final s = await demoServices();
      await t.pumpWidget(testApp(s, formFactor: form));
      await settle(t);

      Future<Rect> message() async {
        ScaffoldMessenger.of(t.element(find.byType(AppShell)))
          ..removeCurrentSnackBar()
          ..showSnackBar(const SnackBar(content: Text('Done')));
        await settle(t);
        return t.getRect(
          find
              .descendant(
                of: find.byType(SnackBar),
                matching: find.byType(Material),
              )
              .first,
        );
      }

      final alone = await message();
      expect(size.height - alone.bottom, lessThan(110));

      final track = (await libraryMusic(s.library).musicTracks().first).first;
      await s.music.play([
        PlayRequest(uri: track.item.playbackUri, title: track.item.title),
      ]);
      await settle(t);
      final above = await message();
      final mini = t.getRect(find.byType(NowPlayingBar));
      expect(above.bottom, lessThanOrEqualTo(mini.top));
      expect(mini.top - above.bottom, lessThan(24), reason: 'right above it');

      await s.music.stop();
      await settle(t);
      expect(find.byType(NowPlayingBar), findsNothing);
      expect(await message(), alone);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }
}
