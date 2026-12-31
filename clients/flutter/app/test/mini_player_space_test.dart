// SPDX-License-Identifier: MPL-2.0
//
// BUG-292: a message at the bottom stands above the mini player and where it
// always did while nothing plays.
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/cast/cast_controller.dart';
import 'package:kinolune/cast/cast_plan.dart';
import 'package:kinolune/cast/cast_platform.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/integration/player.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/home_screen.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:kinolune/widgets/form_window.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_cast.dart';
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

      // On a TV the music is in the top bar (DSN-064); a film cast from it
      // is still over the page.
      final tv = form == FormFactor.tv;
      CastController? cast;
      if (tv) {
        cast = await castingTo(
          const CastDevice(id: 'cc1', name: 'TV', tech: CastTech.googleCast),
        );
        CastController.instance = cast;
        addTearDown(() => CastController.instance = null);
        await t.pumpWidget(const SizedBox());
        await t.pumpWidget(testApp(s, formFactor: form));
      } else {
        final track = (await libraryMusic(s.library).musicTracks().first).first;
        await s.music.play([
          PlayRequest(uri: track.item.playbackUri, title: track.item.title),
        ]);
      }
      final bar = tv
          ? find.byKey(const ValueKey('cast-mini-bar'))
          : find.byType(NowPlayingBar);
      await settle(t);
      final above = await message();
      final mini = t.getRect(bar);
      expect(above.bottom, lessThanOrEqualTo(mini.top));
      expect(mini.top - above.bottom, lessThan(24), reason: 'right above it');

      await (cast?.stop() ?? s.music.stop());
      await settle(t);
      expect(bar, findsNothing);
      expect(await message(), alone);
      await t.pumpWidget(const SizedBox());
      cast?.dispose();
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

  testWidgets('BUG-637: a field is typed in clear of the mini player', (
    t,
  ) async {
    setSurface(t, const Size(390, 844));
    final s = await demoServices();
    await t.pumpWidget(testApp(s, formFactor: FormFactor.phone));
    await settle(t);
    final track = (await libraryMusic(s.library).musicTracks().first).first;
    await s.music.play([
      PlayRequest(uri: track.item.playbackUri, title: track.item.title),
    ]);
    await settle(t);
    final text = TextEditingController();
    addTearDown(text.dispose);
    Navigator.of(t.element(find.byType(HomeScreen))).push(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          body: SingleChildScrollView(
            child: Column(
              children: [
                const SizedBox(height: 420),
                KField(
                  fieldKey: const ValueKey('typed-field'),
                  label: 'Password',
                  controller: text,
                ),
                const SizedBox(height: 700),
              ],
            ),
          ),
        ),
      ),
    );
    await settle(t);
    // The keyboard comes with the field.
    t.view.viewInsets = const FakeViewPadding(bottom: 320);
    addTearDown(t.view.resetViewInsets);
    await t.showKeyboard(find.byKey(const ValueKey('typed-field')));
    await settle(t);
    // BUG-480: it is away while the keyboard is out, back after it.
    expect(find.byType(NowPlayingBar), findsNothing);
    final field = t.getRect(find.byKey(const ValueKey('typed-field')));
    expect(field.bottom, lessThanOrEqualTo(844 - 320));
    t.view.resetViewInsets();
    await settle(t);
    expect(find.byType(NowPlayingBar), findsOneWidget);
    await s.music.stop();
    await settle(t);
  });
}
