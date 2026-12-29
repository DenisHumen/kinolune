// SPDX-License-Identifier: MPL-2.0
//
// The price of the glass (DSN-053, docs/design/design-system-v3.md §9): how
// many times a frame blurs what lies under it. Each BackdropFilterLayer is
// one pass over the picture, whatever shader draws the edge, so they are
// counted in the layers of the frame. KINOLUNE_BLUR_REPORT=1 prints the
// numbers.

import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/app.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaPerformanceProfile;
import 'package:pa_player/pa_player.dart' show PlayerScreen;

import 'support/test_app.dart';

const _targets = <(String, FormFactor, Size)>[
  ('desktop', FormFactor.desktop, Size(1440, 900)),
  ('tablet', FormFactor.phone, Size(834, 1112)),
  ('phone', FormFactor.phone, Size(390, 844)),
  ('tv', FormFactor.tv, Size(960, 540)),
];

/// The most passes a frame of the page may take, by screen and device: what
/// the screens take now. The design system allows three at the very most, so
/// a number here grows only with a reason, and never over three. On a TV one
/// more than before DSN-064: the bar is two capsules, not one strip.
const _most = <String, Map<String, int>>{
  'home': {'desktop': 1, 'tablet': 1, 'phone': 1, 'tv': 2},
  'movies': {'desktop': 1, 'tablet': 1, 'phone': 2, 'tv': 2},
  'film': {'desktop': 3, 'tablet': 3, 'phone': 3, 'tv': 3},
  'show': {'desktop': 3, 'tablet': 3, 'phone': 3, 'tv': 3},
  'player': {'desktop': 2, 'tablet': 2, 'phone': 3, 'tv': 2},
};

/// Passes of the frame on screen.
int _passes(WidgetTester t) {
  var n = 0;
  void visit(Layer layer) {
    if (layer is BackdropFilterLayer) n++;
    if (layer is ContainerLayer) {
      for (var c = layer.firstChild; c != null; c = c.nextSibling) {
        visit(c);
      }
    }
  }

  // ignore: invalid_use_of_protected_member
  visit(t.binding.renderViews.single.debugLayer!);
  return n;
}

void main() {
  for (final weak in [false, true]) {
    for (final (name, ff, size) in _targets) {
      final device = weak ? 'weak $name' : name;
      testWidgets('blur passes, $device', (t) async {
        setSurface(t, size);
        final seen = <String, int>{};
        Future<void> count(String page) async {
          // Both at rest and scrolled, where bars and shades change.
          var most = _passes(t);
          final scroll = find
              .byWidgetPredicate(
                (w) =>
                    w is Scrollable &&
                    axisDirectionToAxis(w.axisDirection) == Axis.vertical,
              )
              .hitTestable();
          if (page != 'player' && scroll.evaluate().isNotEmpty) {
            final p = t.state<ScrollableState>(scroll.first).position;
            p.jumpTo((p.pixels + 300).clamp(0, p.maxScrollExtent));
            await settle(t, 8);
            final n = _passes(t);
            if (n > most) most = n;
            p.jumpTo(0);
            await settle(t, 8);
          }
          seen[page] = most;
        }

        Future<void> open(Section section) async {
          await t.pumpWidget(const SizedBox());
          await settle(t, 2);
          await t.pumpWidget(
            KinoluneApp(
              services: await demoServices(
                library: FakeLibrary.demo(
                  scanStepDelay: Duration.zero,
                  openFilms: true,
                ),
              ),
              performance: weak
                  ? PaPerformanceProfile.reduced
                  : PaPerformanceProfile.full,
              formFactor: ff,
              initialSection: section,
            ),
          );
          await settle(t, 20);
        }

        await open(Section.home);
        await count('home');
        await open(Section.shows);
        await t.ensureVisible(posterOf('Moonlit Bureau').first);
        await settle(t, 6);
        await t.tap(posterOf('Moonlit Bureau').hitTestable().first);
        await settle(t, 20);
        // Several seasons: their tabs are a capsule of their own.
        expect(find.byKey(const ValueKey('season-tabs')), findsOneWidget);
        await count('show');
        // DSN-054: the pages that joined the look later.
        for (final s in [Section.music, Section.search, Section.settings]) {
          await open(s);
          await count(s.name);
        }
        await open(Section.movies);
        await count('movies');
        final poster = find.byWidgetPredicate(
          (w) => w is PosterCard && w.item.title == 'Tears of Steel',
        );
        await t.ensureVisible(poster.first);
        await settle(t, 6);
        await t.tap(poster.hitTestable().first);
        await settle(t, 20);
        await count('film');
        await t.tap(find.byKey(detailPlayKey));
        await settle(t, 8);
        final player = t.state<State>(find.byType(PlayerScreen)) as dynamic;
        player.osd.show(); // ignore: avoid_dynamic_calls
        await settle(t, 14);
        await count('player');
        if (Platform.environment['KINOLUNE_BLUR_REPORT'] != null) {
          debugPrint('BLUR $device $seen');
        }
        for (final MapEntry(key: page, value: n) in seen.entries) {
          // A weak device blurs nothing at all.
          final most = weak ? 0 : _most[page]?[name] ?? 3;
          expect(n, lessThanOrEqualTo(most), reason: '$page, $device');
        }
        await t.pumpWidget(const SizedBox());
        await settle(t, 2);
      });
    }
  }
}
