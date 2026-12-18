// SPDX-License-Identifier: MPL-2.0

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../theme/kinolune_theme.dart';

/// The match confidence under the title, with 8 px above it. UI-043: quiet
/// with the review inbox: a sure match says nothing, and an unsure one is
/// the inbox's to show (the review strip right under it), so the line
/// stays only for a library without an inbox.
class MatchBadge extends StatelessWidget {
  const MatchBadge({super.key, required this.confidence});
  final double? confidence;

  @override
  Widget build(BuildContext context) {
    final c = confidence;
    if (c == null) return const SizedBox.shrink();
    final inbox = context
        .getInheritedWidgetOfExactType<Services>()
        ?.notifier
        ?.reviewInbox;
    if (inbox != null) return const SizedBox.shrink();
    final low = c < .75;
    // DSN-051: a sure match says nothing (writing.md: no jargon); only an
    // unsure one asks to be checked.
    if (!low) return const SizedBox.shrink();
    final row = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          low ? Icons.help_outline : Icons.verified_outlined,
          size: 14,
          color: low ? KColors.statusWarning : KColors.textSecondary,
        ),
        const SizedBox(width: 4),
        Text(
          low
              ? context.l10n.detailMatchUncertain(c)
              : context.l10n.detailMatched(c),
          style: Theme.of(context).textTheme.labelSmall
              ?.copyWith(color: low ? KColors.statusWarning : null),
        ),
      ],
    );
    return Padding(padding: const EdgeInsets.only(top: 8), child: row);
  }
}
