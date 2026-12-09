// SPDX-License-Identifier: MPL-2.0
//
// «Оформление» (DSN-030): «Уменьшить прозрачность» — liquid glass becomes
// opaque panels without blur and the drifting light under pages goes out,
// on every screen at once (app.dart passes it to PaGlassSettings). The
// system high-contrast flag does the same without this switch.
// «Приглушать просмотренное» (UI-068): cards of watched titles are a little
// greyer until focused (widgets/watched_dim.dart); on by default.

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../widgets/settings_tiles.dart';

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
        ValueListenableBuilder<bool>(
          valueListenable: services.dimWatched,
          builder: (context, on, _) => SettingsSwitchTile(
            key: const ValueKey('settings-dim-watched'),
            icon: Icons.visibility_outlined,
            title: l.settingsDimWatched,
            subtitle: l.settingsDimWatchedSubtitle,
            value: on,
            onChanged: services.setDimWatched,
          ),
        ),
      ],
    );
  }
}
