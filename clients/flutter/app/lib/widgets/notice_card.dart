// SPDX-License-Identifier: MPL-2.0

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

import '../l10n/l10n.dart';
import '../theme/kinolune_theme.dart';
import 'focusable.dart';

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
    final theme = Theme.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 620),
      child: PaGlass(
        level: PaGlassLevel.thick,
        borderRadius: BorderRadius.circular(KDensity.of(context).panelRadius),
        child: Material(
          type: MaterialType.transparency,
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(widget.icon, color: KColors.accentSoft, size: 22),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        widget.title,
                        style: theme.textTheme.titleMedium,
                      ),
                    ),
                    if (!_more)
                      IconButton(
                        key: widget.moreKey,
                        tooltip: l.frameSearchNoticeMore,
                        color: KColors.textSecondary,
                        onPressed: () => setState(() => _more = true),
                        icon: const Icon(Icons.info_outline, size: 20),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  _more ? widget.body : widget.short!,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: KColors.textSecondary,
                  ),
                ),
                if (_more) ...[
                  const SizedBox(height: 6),
                  Text(
                    widget.where,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: KColors.textSecondary,
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    KButton(
                      key: widget.okKey,
                      label: l.frameSearchNoticeOk,
                      icon: Icons.check,
                      primary: true,
                      onPressed: widget.onOk,
                    ),
                    KButton(
                      key: widget.offKey,
                      label: l.frameSearchNoticeTurnOff,
                      icon: Icons.block,
                      onPressed: widget.onTurnOff,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
