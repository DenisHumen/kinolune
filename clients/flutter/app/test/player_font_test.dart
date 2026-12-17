// SPDX-License-Identifier: MPL-2.0
//
// BUG-193: the player's screens and the mini player speak the app's
// typeface. The app is on the `material_ui` package and the player on
// `flutter/material`, so the player cannot read the app's theme.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:material_ui/material_ui.dart' show Brightness;
import 'package:pa_player/pa_player.dart' show PaTokens;

void main() {
  test('the player has the family and the colours of the app', () {
    final app = buildKinoluneTheme(FormFactor.desktop);
    final player = PaTokens.theme;
    expect(
      player.textTheme.bodyMedium!.fontFamily,
      app.textTheme.bodyMedium!.fontFamily,
    );
    expect(player.textTheme.bodyMedium!.fontFamily, isNotNull);
    expect(player.colorScheme.primary, PaTokens.accent);
    expect(player.brightness, Brightness.dark);
  });
}
