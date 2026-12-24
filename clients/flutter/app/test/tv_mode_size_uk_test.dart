// SPDX-License-Identifier: MPL-2.0
//
// BUG-257: every screen of the large-text checks in the TV mode of a
// computer with a larger interface, locale "uk". The checks are in
// support/text_scale_screens.dart.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';
import 'support/text_scale_screens.dart';

void main() {
  setUpAll(loadAppFonts);
  tvModeSizeTests(const Locale('uk'));
}
