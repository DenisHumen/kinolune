// SPDX-License-Identifier: MPL-2.0
//
// A small window over a page in glass and light (DSN-054): a title, words or
// a field, and the actions as capsules, at most one of them white. The glass
// and the blur of the page behind come from [showKDialog]; this is only what
// stands on it, instead of the Material AlertDialog with its text buttons.

import 'package:material_ui/material_ui.dart';

import '../theme/kinolune_theme.dart';

class KWindow extends StatelessWidget {
  const KWindow({
    super.key,
    required this.title,
    this.message,
    this.child,
    required this.actions,
    this.maxWidth = 440,
  });

  final String title;
  final String? message;

  /// A field or a list under the words.
  final Widget? child;

  /// [KButton]s, the way out first. Side by side at the end, under each
  /// other when large text needs the width: then the main one is on top.
  final List<Widget> actions;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final pad = d.isCompact(context) ? 22.0 : 28.0;
    return Dialog(
      insetPadding: EdgeInsets.all(d.isTv ? 40 : 20),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: SingleChildScrollView(
          padding: EdgeInsets.all(pad),
          child: Semantics(
            scopesRoute: true,
            namesRoute: true,
            explicitChildNodes: true,
            label: title,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  header: true,
                  child: Text(title, style: theme.headlineSmall),
                ),
                if (message case final m?) ...[
                  const SizedBox(height: 8),
                  Text(
                    m,
                    style: theme.bodyLarge?.copyWith(
                      color: KColors.textSecondary,
                    ),
                  ),
                ],
                if (child case final c?) ...[const SizedBox(height: 18), c],
                const SizedBox(height: 24),
                FocusTraversalGroup(
                  child: OverflowBar(
                    alignment: MainAxisAlignment.end,
                    spacing: d.isTv ? 20 : 12,
                    overflowAlignment: OverflowBarAlignment.end,
                    overflowDirection: VerticalDirection.up,
                    overflowSpacing: 10,
                    children: actions,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
