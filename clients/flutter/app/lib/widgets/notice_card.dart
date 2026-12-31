// SPDX-License-Identifier: MPL-2.0

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../theme/kinolune_theme.dart';
import 'focusable.dart';
import 'k_panel.dart';
import 'thing_row.dart';

/// A Home card that tells once what leaves the device (trace.moe frames,
/// the count of installs): the text, where to change it later, «Понятно»
/// and «Выключить». With [short] the card opens as one line, the rest is
/// behind «Подробнее».
class NoticeCard extends StatefulWidget {
  const NoticeCard({
    super.key,
    required this.icon,
    required this.title,
    this.short,
    this.moreKey,
    required this.body,
    required this.where,
    required this.okKey,
    required this.onOk,
    required this.offKey,
    required this.onTurnOff,
  });

  final IconData icon;
  final String title;

  /// Shown instead of [body] and [where] until the user asks for more.
  final String? short;
  final Key? moreKey;
  final String body;

  /// Where the switch is.
  final String where;
  final Key okKey;
  final VoidCallback onOk;
  final Key offKey;
  final VoidCallback onTurnOff;

  @override
  State<NoticeCard> createState() => _NoticeCardState();
}

class _NoticeCardState extends State<NoticeCard> {
  late bool _more = widget.short == null;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final quiet = theme.bodyMedium?.copyWith(color: KColors.textSecondary);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 620),
      // Content of the page, not a thing over it: matte (DSN-053).
      child: KPanel(
        borderRadius: BorderRadius.circular(d.panelRadius),
        padding: const EdgeInsets.fromLTRB(18, 14, 14, 16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ThingPicture(icon: widget.icon, size: 40),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(widget.title, style: theme.titleMedium),
                      ),
                      if (!_more)
                        RowButton(
                          key: widget.moreKey,
                          icon: Icons.expand_more_rounded,
                          label: l.frameSearchNoticeMore,
                          onPressed: () => setState(() => _more = true),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(_more ? widget.body : widget.short!, style: quiet),
                  if (_more) ...[
                    const SizedBox(height: 6),
                    Text(widget.where, style: rowDetailStyle(context)),
                  ],
                  const SizedBox(height: 14),
                  // Two equal answers: the white action of Home is the film.
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      KButton(
                        key: widget.okKey,
                        label: l.frameSearchNoticeOk,
                        // On a phone the two stand in one line (BUG-456).
                        icon: d.isPhone ? null : Icons.check_rounded,
                        onPressed: widget.onOk,
                      ),
                      KButton(
                        key: widget.offKey,
                        label: l.frameSearchNoticeTurnOff,
                        icon: d.isPhone ? null : Icons.block_rounded,
                        onPressed: widget.onTurnOff,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
