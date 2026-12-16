// SPDX-License-Identifier: MPL-2.0

import 'dart:async';

import 'package:material_ui/material_ui.dart';

/// Keeps a tap from landing on the wrong row (BUG-157): for a moment after
/// [revision] changes, [child] ignores touches and clicks. Put it around
/// rows that move when a list above them, or they themselves, grow — devices
/// found on the network come in while the finger is on its way. Keyboard and
/// remote focus are not affected: they follow the widget.
///
/// What changes right after the rows came on screen does not count: nobody
/// has aimed at them yet, and the first results often come at once.
class ShiftGuard extends StatefulWidget {
  const ShiftGuard({super.key, required this.revision, required this.child});

  /// Changes when the rows move, e.g. their number.
  final Object? revision;
  final Widget child;

  /// Long enough for a finger that was already coming down.
  static const pause = Duration(milliseconds: 450);

  @override
  State<ShiftGuard> createState() => _ShiftGuardState();
}

class _ShiftGuardState extends State<ShiftGuard> {
  Timer? _timer;

  /// The rows have just come on screen.
  bool _fresh = true;
  late final Timer _opening = Timer(ShiftGuard.pause, () => _fresh = false);

  @override
  void initState() {
    super.initState();
    _opening;
  }

  @override
  void didUpdateWidget(ShiftGuard old) {
    super.didUpdateWidget(old);
    if (_fresh || old.revision == widget.revision) return;
    _timer?.cancel();
    _timer = Timer(ShiftGuard.pause, () {
      if (mounted) setState(() => _timer = null);
    });
  }

  @override
  void dispose() {
    _opening.cancel();
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      AbsorbPointer(absorbing: _timer != null, child: widget.child);
}
