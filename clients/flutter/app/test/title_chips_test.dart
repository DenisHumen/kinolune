// SPDX-License-Identifier: MPL-2.0
//
// PKG-013: quality and ratings on the page of a title, with the app's own
// fonts: where the line breaks depends on them.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/detail_sections.dart' show TechBadge;
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

void main() {
  setUpAll(loadAppFonts);

  // The page of a film on an iPad stands in the App Store's pictures.
  for (final (name, size) in const [
    ('iPad', Size(834, 1210)),
    ('iPad on its side', Size(1210, 834)),
    ('a wide window', Size(1600, 900)),
  ]) {
    testWidgets('the chips of a title stand in one row, $name', (t) async {
      setSurface(t, size);
      final services = await demoServices();
      await t.pumpWidget(
        testApp(
          services,
          formFactor: FormFactor.phone,
          section: Section.movies,
        ),
      );
      await settle(t, 10);
      await tapPoster(t, 'The Quiet Orbit');
      await settle(t, 10);
      final chips = find.descendant(
        of: find.byKey(const ValueKey('detail-meta')),
        matching: find.byWidgetPredicate(
          (w) => w is TechBadge || w is Text && (w.data ?? '').contains('TMDB'),
        ),
      );
      expect(chips, findsAtLeast(4));
      expect({
        for (final e in chips.evaluate())
          t.getCenter(find.byWidget(e.widget)).dy.round(),
      }, hasLength(1));
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }
}
