// SPDX-License-Identifier: MPL-2.0
//
// "Copied", said where it was pressed (BUG-497): a message at the bottom of
// the page lies under the window the press was made in.

import 'dart:async';

import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Copies [text]; for two seconds after that [builder] gets `copied: true`
/// and answers in place.
class Copied extends StatefulWidget {
  const Copied({
    super.key,
    required this.text,
    required this.said,
    required this.builder,
  });

  final String text;

  /// What a screen reader hears after the press.
  final String said;
  final Widget Function(BuildContext context, VoidCallback copy, bool copied)
  builder;

  @override
  State<Copied> createState() => _CopiedState();
}

class _CopiedState extends State<Copied> {
  Timer? _over;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.text));
    if (!mounted) return;
    _over?.cancel();
    unawaited(
      SemanticsService.sendAnnouncement(
        View.of(context),
        widget.said,
        Directionality.of(context),
      ),
    );
    setState(() {
      _over = Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() => _over = null);
      });
    });
  }

  @override
  void dispose() {
    _over?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, () => unawaited(_copy()), _over != null);
}
