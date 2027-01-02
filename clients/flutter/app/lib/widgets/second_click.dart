// SPDX-License-Identifier: MPL-2.0
import 'dart:async';

import 'package:flutter/widgets.dart';

/// A page that took the place of another one at a click: the second click of
/// a double click is meant for what was there, and opened whatever lay under
/// the pointer (BUG-680). For the time of a double click pointers and fingers
/// do nothing here; keys and a remote work at once.
class AfterClick extends StatefulWidget {
  const AfterClick({super.key, required this.child});

  /// As long as the slowest double click Windows waits for by itself.
  static const wait = Duration(milliseconds: 500);

  final Widget child;

  @override
  State<AfterClick> createState() => _AfterClickState();
}

class _AfterClickState extends State<AfterClick> {
  late final Timer _timer;
  bool _deaf = true;

  @override
  void initState() {
    super.initState();
    _timer = Timer(AfterClick.wait, () => setState(() => _deaf = false));
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      AbsorbPointer(absorbing: _deaf, child: widget.child);
}
