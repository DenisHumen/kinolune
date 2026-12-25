// SPDX-License-Identifier: MPL-2.0
//
// BUG-045: Settings → Devices, Twitch: a device removed from the family may
// still be signed in. While this device's sign-in is the shared one, "Sign
// out on all devices" is the way; when the removed device has made the
// sign-in its own, or nobody is signed in here, only the settings of Twitch
// end it, and the user says when that is done.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../services/external_links.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/settings_tiles.dart' show copyLink;
import 'twitch_auth_sync.dart';

/// Where Twitch lists the connected apps with "Disconnect".
const kTwitchConnectionsUrl = 'https://www.twitch.tv/settings/connections';

class RemovedDeviceWarning extends StatelessWidget {
  const RemovedDeviceWarning({
    super.key,
    required this.auth,
    required this.state,
  });

  final TwitchAuthSync auth;
  final TwitchSharedState state;

  /// In the browser, or copied where there is none (TVs).
  static Future<void> _open(BuildContext context) async {
    if (await openExternalLink(Uri.parse(kTwitchConnectionsUrl))) return;
    if (context.mounted) await copyLink(context, kTwitchConnectionsUrl);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final onlyTwitch = state.removedDeviceTookSignIn || state.login == null;
    return Padding(
      key: const ValueKey('devices-twitch-removed-device-warning'),
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.warning_amber_rounded, color: KColors.statusWarning),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  onlyTwitch
                      ? l.twitchRemovedDeviceTook
                      : l.twitchRevokeRotationWarning,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    KButton(
                      key: const ValueKey('devices-twitch-connections'),
                      label: l.twitchRemovedDeviceOpen,
                      icon: Icons.open_in_new,
                      onPressed: () => unawaited(_open(context)),
                    ),
                    if (onlyTwitch)
                      KButton(
                        key: const ValueKey('devices-twitch-disconnected'),
                        label: l.twitchRemovedDeviceDone,
                        icon: Icons.check,
                        onPressed: () =>
                            unawaited(auth.removedDeviceDisconnected()),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
