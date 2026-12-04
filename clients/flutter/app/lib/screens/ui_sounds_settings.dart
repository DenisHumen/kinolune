// SPDX-License-Identifier: MPL-2.0
//
// «Звуки интерфейса» (UI-065): soft sounds of the focus, OK, Back, tabs and
// switches. Shown where the device plays them (Android); on by default on
// TV, off on phones. The system «Sound effects» switch wins: the native
// part plays nothing when it is off.

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../widgets/settings_tiles.dart';

class UiSoundsSettingsSection extends StatelessWidget {
  const UiSoundsSettingsSection({super.key});

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final l = context.l10n;
    return SettingsSection(
      key: const ValueKey('settings-section-ui-sounds'),
      icon: Icons.volume_up_rounded,
      title: l.settingsUiSoundsTitle,
      subtitle: l.settingsUiSoundsSubtitle,
      children: [
        ValueListenableBuilder<bool>(
          valueListenable: services.uiSounds.enabled,
          builder: (context, on, _) => SettingsSwitchTile(
            key: const ValueKey('settings-ui-sounds'),
            icon: Icons.volume_up_rounded,
            title: l.settingsUiSoundsSwitch,
            subtitle: l.settingsUiSoundsSwitchSubtitle,
            value: on,
            onChanged: services.setUiSoundsEnabled,
          ),
        ),
      ],
    );
  }
}
