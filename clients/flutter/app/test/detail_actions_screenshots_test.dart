// SPDX-License-Identifier: MPL-2.0
//
// Before/after screenshots of the buttons of a movie and a show page
// (DSN-038): the hero with its row of buttons and the open «•••» menu on a
// phone (390×844), a desktop (1440×900) and a TV (960×540 logical,
// 1920×1080 pixels). Only the demo library. The images go to
// $KINOLUNE_SCREENSHOTS_DIR when it is set
// (docs/qa/redesign-2026-12-10/dsn-038/); without it the test is skipped
// (detail_actions_test covers the behaviour and the goldens):
//   KINOLUNE_SCREENSHOTS_DIR=/tmp/shots flutter test test/detail_actions_screenshots_test.dart

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaAmbientLight, PaAmbientMode;

import 'support/test_app.dart';

/// Only when the frames are written somewhere.
final _skip = (Platform.environment['KINOLUNE_SCREENSHOTS_DIR'] ?? '').isEmpty;

void main() {
  setUpAll(loadAppFonts);
  // The ambient light is part of the look (off in the other tests).
  setUp(() => PaAmbientLight.forceMode = PaAmbientMode.still);
  tearDown(() => PaAmbientLight.forceMode = PaAmbientMode.off);

  final targets = <(String, FormFactor, Size, double)>[
    ('phone', FormFactor.phone, const Size(390, 844), 1),
    ('desktop', FormFactor.desktop, const Size(1440, 900), 1),
    ('tv', FormFactor.tv, const Size(960, 540), 2),
  ];

  for (final (name, ff, size, dpr) in targets) {
    for (final (kind, section) in [
      ('movie', Section.movies),
      ('show', Section.shows),
    ]) {
      testWidgets('$kind buttons, $name', skip: _skip, (t) async {
        setSurface(t, size, dpr: dpr);
        final services = await demoServices();
        await t.pumpWidget(
          testApp(services, formFactor: ff, section: section),
        );
        await settle(t, 20);
        await t.tap(find.byType(PosterCard).first);
        await settle(t, 20);
        await capture(t, '$kind-$name');
        // After DSN-038: the «•••» menu (keyed by a string, so the test
        // also runs on the code before it for the «before» shots).
        final more = find.byKey(const ValueKey('detail-more'));
        if (more.evaluate().isNotEmpty) {
          await t.ensureVisible(more);
          await settle(t, 4);
          await t.tap(more);
          await settle(t, 10);
          await capture(t, '$kind-menu-$name');
        }
        await t.pumpWidget(const SizedBox());
        await settle(t, 2);
      });
    }
  }
}
