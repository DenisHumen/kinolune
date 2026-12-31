// SPDX-License-Identifier: MPL-2.0
//
// BUG-094: what the video player shows when this build has no player engine
// (libmpv could not be loaded, e.g. an iOS build without Mpv.framework):
// a plain message and a way back instead of Flutter's red error screen.
import 'package:flutter/material.dart';
import 'package:pa_design/pa_design.dart' show paBackIcon;

import '../ui/focus_button.dart';
import '../ui/tokens.dart';
import '../l10n/pa_player_strings.dart';
import 'player_prompts.dart';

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
          return Scaffold(
            backgroundColor: PaTokens.videoBlack,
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
                      icon: paBackIcon,
                      tooltip: s.back,
                      onPressed: onBack,
                    ),
                  ),
                  PlayerMessage(
                    icon: Icons.videocam_off_outlined,
                    title: s.playerUnavailable,
                    hint: s.playerUnavailableHint,
                    below: name.isEmpty
                        ? null
                        : Text(
                            name,
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodyMedium
                                ?.copyWith(color: PaTokens.textSecondary),
                          ),
                    actions: [
                      PromptButton(
                        key: const ValueKey('player-unavailable-close'),
                        primary: true,
                        icon: paBackIcon,
                        autofocus: true,
                        label: s.back,
                        onPressed: onBack,
                      ),
                    ],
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
