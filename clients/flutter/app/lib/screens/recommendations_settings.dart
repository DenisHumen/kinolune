// SPDX-License-Identifier: MPL-2.0
//
// «Персональные подборки» (LIB-032, ADR-NNNN): the
// on-device watch journal and taste may shape the picks of «Мне повезёт»
// and the Home rows. Everything is computed and kept on this device; off
// means no journal is kept and the picks keep their plain order.

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../widgets/settings_tiles.dart';

class RecommendationsSettingsSection extends StatelessWidget {
  const RecommendationsSettingsSection({super.key});

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final l = context.l10n;
    return SettingsSection(
      key: const ValueKey('settings-section-recommendations'),
      icon: Icons.auto_awesome_outlined,
      title: l.settingsRecommendationsTitle,
      subtitle: l.settingsRecommendationsSubtitle,
      children: [
        ValueListenableBuilder<bool>(
          valueListenable: services.recommendationsEnabled,
          builder: (context, on, _) => SettingsSwitchTile(
            key: const ValueKey('settings-recommendations'),
            icon: Icons.auto_awesome_outlined,
            title: l.settingsRecommendationsSwitch,
            subtitle: l.settingsRecommendationsSwitchSubtitle,
            value: on,
            onChanged: services.setRecommendationsEnabled,
          ),
        ),
      ],
    );
  }
}
