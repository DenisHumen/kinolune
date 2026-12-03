// SPDX-License-Identifier: MPL-2.0
//
// Large text (QA-009, UI-061), locale "ru", surfaces of the "desktop_tv" group.
// The checks are in support/text_scale_screens.dart; the suite is split into
// files so that the runner spreads it over workers.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';
import 'support/text_scale_screens.dart';

void main() {
  setUpAll(loadAppFonts);
  textScaleTests(const Locale('ru'), textScaleShards['desktop_tv']!);
}
