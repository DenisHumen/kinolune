// SPDX-License-Identifier: MPL-2.0
//
// DSN-036: «Палитра (сравнение)» — a hidden row of «Оформление» (shown with
// the advanced settings) that redraws the whole app in another palette of
// `design/tokens/palettes` to compare them side by side. It does not change
// the default palette (`KColors.defaultPalette`): «по умолчанию» clears the
// choice. `app.dart` applies the choice to every screen at once.

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaPalette;

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/settings_tiles.dart';

/// The palette row; options are every generated palette (`PaPalette.values`).
class PaletteCompareTile extends StatelessWidget {
  const PaletteCompareTile({super.key});

  /// The name of [palette] in the UI language; an unknown file keeps its
  /// file name.
  static String nameOf(AppLocalizations l, String palette) => switch (palette) {
    'bordeaux-graphite' => l.settingsPaletteBordeauxGraphite,
    'graphite-silver' => l.settingsPaletteGraphiteSilver,
    'onyx' => l.settingsPaletteOnyx,
    _ => palette,
  };

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final l = context.l10n;
    final fallback = KColors.defaultPalette.name;
    return ValueListenableBuilder<String?>(
      valueListenable: services.designPalette,
      builder: (context, picked, _) => SettingsChoiceTile<String>(
        key: const ValueKey('settings-palette'),
        icon: Icons.palette_outlined,
        title: l.settingsPalette,
        hint: l.settingsPaletteHint,
        value: PaPalette.values.containsKey(picked) ? picked! : fallback,
        options: PaPalette.values.keys.toList(),
        label: (p) => p == fallback
            ? l.settingsPaletteDefault(nameOf(l, p))
            : nameOf(l, p),
        onChanged: (p) => services.setDesignPalette(p == fallback ? null : p),
      ),
    );
  }
}
