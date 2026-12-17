// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/widgets.dart';

/// Gives screen readers a new tree when [tag] changes.
///
/// BUG-200: the TV mode moves the navigators of the sections to another
/// place of the tree (they have global keys). Flutter's accessibility bridge
/// for Windows, macOS and Linux refuses the update that moves their nodes
/// («will not be in the tree and is not the new root») and every one after
/// it, so a screen reader stays on the old screen until a restart. Without
/// semantics for one frame the old nodes go and the new ones are added, not
/// moved.
class SemanticsRestart extends StatefulWidget {
  const SemanticsRestart({super.key, required this.tag, required this.child});

  final Object tag;
  final Widget child;

  @override
  State<SemanticsRestart> createState() => _SemanticsRestartState();
}

class _SemanticsRestartState extends State<SemanticsRestart> {
  bool _out = false;

  @override
  void didUpdateWidget(SemanticsRestart old) {
    super.didUpdateWidget(old);
    if (old.tag == widget.tag) return;
    _out = true;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (mounted) setState(() => _out = false);
      })
      ..ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) =>
      ExcludeSemantics(excluding: _out, child: widget.child);
}
