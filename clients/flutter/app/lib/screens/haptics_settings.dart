// SPDX-License-Identifier: MPL-2.0
//
// «Тактильная отдача» (UI-062): on phones only — the switch and the
// strength. The system «Touch feedback» / «System Haptics» switch wins: the
// native part plays nothing when it is off.

import 'package:material_ui/material_ui.dart';
import 'package:pa_haptics/pa_haptics.dart';

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../widgets/settings_tiles.dart';

String hapticIntensityLabel(AppLocalizations l, HapticIntensity i) =>
    switch (i) {
      HapticIntensity.light => l.settingsHapticsLight,
      HapticIntensity.medium => l.settingsHapticsMedium,
      HapticIntensity.strong => l.settingsHapticsStrong,
    };

class HapticsSettingsSection extends StatelessWidget {
  const HapticsSettingsSection({super.key});

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final haptics = services.haptics;
    final l = context.l10n;
    return SettingsSection(
      key: const ValueKey('settings-section-haptics'),
      icon: Icons.vibration_rounded,
      title: l.settingsHapticsTitle,
      subtitle: l.settingsHapticsSubtitle,
      children: [
        ValueListenableBuilder<bool>(
          valueListenable: haptics.enabled,
          builder: (context, on, _) => SettingsSwitchTile(
            key: const ValueKey('settings-haptics'),
            icon: Icons.vibration_rounded,
            title: l.settingsHapticsSwitch,
            subtitle: l.settingsHapticsSwitchSubtitle,
            value: on,
            onChanged: services.setHapticsEnabled,
          ),
        ),
        ValueListenableBuilder<bool>(
          valueListenable: haptics.enabled,
          builder: (context, on, _) => !on
              ? const SizedBox.shrink()
              : ValueListenableBuilder<HapticIntensity>(
                  valueListenable: haptics.intensity,
                  builder: (context, level, _) =>
                      SettingsChoiceTile<HapticIntensity>(
                        key: const ValueKey('settings-haptics-intensity'),
                        icon: Icons.tune_rounded,
                        title: l.settingsHapticsIntensity,
                        value: level,
                        options: HapticIntensity.values,
                        label: (i) => hapticIntensityLabel(l, i),
                        onChanged: services.setHapticsIntensity,
                      ),
                ),
        ),
      ],
    );
  }
}
