// SPDX-License-Identifier: MPL-2.0
//
// Layouts of the main screens in one locale on desktop, phone, tablet and TV
// without overflows (UI-020, UI-052). The checks are in
// support/l10n_layout_screens.dart; one file per locale so that the runner
// spreads the suite over workers.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_layout_screens.dart';
import 'support/test_app.dart';

void main() {
  setUpAll(loadAppFonts);
  l10nLayoutTests(const Locale('uk'));
}
