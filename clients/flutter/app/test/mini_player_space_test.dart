// SPDX-License-Identifier: MPL-2.0
//
// BUG-292: a message at the bottom stands above the mini player and where it
// always did while nothing plays.
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/integration/player.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/home_screen.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/cards.dart';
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

  // BUG-402: the end of a page scrolls clear of the mini player.
  for (final (name, form, size) in [
    ('desktop', FormFactor.desktop, const Size(1280, 800)),
    ('narrow', FormFactor.desktop, const Size(760, 700)),
    ('tablet', FormFactor.phone, const Size(1024, 768)),
    ('phone', FormFactor.phone, const Size(390, 844)),
  ]) {
    for (final page in ['home', 'movies', 'film', 'show']) {
      testWidgets('the end of a page and the mini player: $page, $name', (
        t,
      ) async {
        setSurface(t, size);
        final s = await demoServices();
        final section = switch (page) {
          'home' => Section.home,
          'show' => Section.shows,
          _ => Section.movies,
        };
        await t.pumpWidget(testApp(s, formFactor: form, section: section));
        await settle(t, 12);
        if (page == 'film' || page == 'show') {
          await t.tap(find.byType(PosterCard).hitTestable().first);
          await settle(t, 12);
        }
        final view = find
            .descendant(
              of: page == 'home'
                  ? find.byType(HomeScreen)
                  : find.byType(CustomScrollView).hitTestable().last,
              matching: find.byWidgetPredicate(
                (w) =>
                    w is Scrollable &&
                    axisDirectionToAxis(w.axisDirection) == Axis.vertical,
              ),
            )
            .first;
        final position = t.state<ScrollableState>(view).position;

        Future<double> end() async {
          // Rows are built and measured on the way.
          for (var i = 0; i < 12; i++) {
            position.jumpTo(position.maxScrollExtent);
            await settle(t, 2);
          }
          var last = 0.0;
          for (final e
              in find
                  .descendant(of: view, matching: find.byType(RichText))
                  .hitTestable()
                  .evaluate()) {
            last = math.max(last, t.getRect(find.byWidget(e.widget)).bottom);
          }
          return last;
        }

        final before = await end();
        final track = (await libraryMusic(s.library).musicTracks().first).first;
        await s.music.play([
          PlayRequest(uri: track.item.playbackUri, title: track.item.title),
        ]);
        await settle(t);
        final after = await end();
        final mini = t.getRect(find.byType(NowPlayingBar));
        expect(after, lessThanOrEqualTo(mini.top));
        expect(before, greaterThan(0));

        // Without it the page ends where it did.
        await s.music.stop();
        await settle(t);
        expect(await end(), before);
        await t.pumpWidget(const SizedBox());
        await settle(t, 2);
      });
    }
  }
}
