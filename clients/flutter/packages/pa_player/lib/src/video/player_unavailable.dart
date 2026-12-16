// SPDX-License-Identifier: MPL-2.0
//
// BUG-094: what the video player shows when this build has no player engine
// (libmpv could not be loaded, e.g. an iOS build without Mpv.framework):
// a plain message and a way back instead of Flutter's red error screen.
import 'package:flutter/material.dart';

import '../ui/focus_button.dart';
import '../ui/tokens.dart';
import '../l10n/pa_player_strings.dart';

/// Full-screen "playback unavailable" message with a back button. The system
/// back gesture and the Android back button close it too.
class PlayerUnavailableView extends StatelessWidget {
  const PlayerUnavailableView({super.key, this.title, required this.onBack});

  /// What the user tried to play, shown small under the message.
  final String? title;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final s = PaPlayerStrings.of(context);
    final name = title?.trim() ?? '';
    return Theme(
      data: PaTokens.theme,
      child: Builder(
        builder: (context) {
          final text = Theme.of(context).textTheme;
          return Scaffold(
            backgroundColor: Colors.black,
            body: SafeArea(
              child: Stack(
                children: [
                  // Not an AppBar: it asks for the localizations of Flutter's
                  // own Material, and the app has those of `material_ui`
                  // (BUG-159).
                  Padding(
                    padding: const EdgeInsets.all(4),
                    child: FocusIconButton(
                      key: const ValueKey('player-unavailable-back'),
                      icon: Icons.arrow_back,
                      tooltip: s.back,
                      onPressed: onBack,
                    ),
                  ),
                  Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 480),
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.videocam_off_outlined, size: 56),
                            const SizedBox(height: 16),
                            Text(
                              s.playerUnavailable,
                              textAlign: TextAlign.center,
                              style: text.titleLarge,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              s.playerUnavailableHint,
                              textAlign: TextAlign.center,
                              style: text.bodyMedium,
                            ),
                            if (name.isNotEmpty) ...[
                              const SizedBox(height: 12),
                              Text(
                                name,
                                textAlign: TextAlign.center,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: text.bodySmall,
                              ),
                            ],
                            const SizedBox(height: 24),
                            FilledButton(
                              key: const ValueKey('player-unavailable-close'),
                              autofocus: true,
                              onPressed: onBack,
                              child: Text(s.back),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
