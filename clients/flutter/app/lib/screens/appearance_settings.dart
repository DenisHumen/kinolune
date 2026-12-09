// SPDX-License-Identifier: MPL-2.0
//
// «Оформление» (DSN-030): «Уменьшить прозрачность» — liquid glass becomes
// opaque panels without blur and the drifting light under pages goes out,
// on every screen at once (app.dart passes it to PaGlassSettings). The
// system high-contrast flag does the same without this switch.

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../widgets/settings_tiles.dart';
import 'palette_settings.dart';

class AppearanceSettingsSection extends StatelessWidget {
  const AppearanceSettingsSection({super.key});

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final l = context.l10n;
    return SettingsSection(
      key: const ValueKey('settings-section-appearance'),
      icon: Icons.blur_on_rounded,
      title: l.settingsAppearanceTitle,
      subtitle: l.settingsAppearanceSubtitle,
      children: [
        ValueListenableBuilder<bool>(
          valueListenable: services.reduceTransparency,
          builder: (context, on, _) => SettingsSwitchTile(
            key: const ValueKey('settings-reduce-transparency'),
            icon: Icons.opacity_rounded,
            title: l.settingsReduceTransparency,
            subtitle: l.settingsReduceTransparencySubtitle,
            value: on,
            onChanged: services.setReduceTransparency,
          ),
        ),
        // DSN-036: palettes side by side, only with the advanced settings.
        ValueListenableBuilder<bool>(
          valueListenable: services.showAdvancedSettings,
          builder: (context, advanced, _) => advanced
              ? const PaletteCompareTile()
              : const SizedBox.shrink(),
        ),
      ],
    );
  }
}
