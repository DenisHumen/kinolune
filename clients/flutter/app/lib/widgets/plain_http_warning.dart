// SPDX-License-Identifier: MPL-2.0
//
// BUG-046: the own server over plain `http://` (TLS turned off, an old TV
// setup). The password — and on a new server the setup code — would cross
// the network readable by anyone on it, so the form says so out loud and
// sends nothing until the user ticks that they understand.

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../theme/kinolune_theme.dart';

/// The warning and its required tick; [acknowledged] is the tick.
class PlainHttpWarning extends StatelessWidget {
  const PlainHttpWarning({
    super.key,
    required this.acknowledged,
    required this.onChanged,
    this.enabled = true,
    this.setup = false,
  });

  final bool acknowledged;
  final ValueChanged<bool> onChanged;
  final bool enabled;

  /// On a new server: the setup code goes with the password.
  final bool setup;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final error = KColors.statusWarning;
    return Container(
      key: const ValueKey('plain-http-warning'),
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      decoration: BoxDecoration(
        border: Border.all(color: error),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.lock_open, color: error),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l.sourcesKinolunePlainHttp,
                      style: theme.textTheme.titleSmall?.copyWith(color: error),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      setup
                          ? l.sourcesFirstConnectPlainHttpSetupBody
                          : l.sourcesFirstConnectPlainHttpBody,
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
          CheckboxListTile(
            key: const ValueKey('plain-http-ack'),
            value: acknowledged,
            enabled: enabled,
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(l.sourcesFirstConnectPlainHttpAck),
            onChanged: (v) => onChanged(v ?? false),
          ),
        ],
      ),
    );
  }
}
