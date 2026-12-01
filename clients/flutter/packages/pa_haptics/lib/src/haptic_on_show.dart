// SPDX-License-Identifier: MPL-2.0

import 'package:flutter/widgets.dart';

import 'haptic_event.dart';
import 'haptics.dart';

/// Fires [event] once when [child] first appears (an error screen), not on
/// every rebuild.
class HapticOnShow extends StatefulWidget {
  const HapticOnShow({super.key, required this.event, required this.child});

  final HapticEvent event;
  final Widget child;

  @override
  State<HapticOnShow> createState() => _HapticOnShowState();
}

class _HapticOnShowState extends State<HapticOnShow> {
  @override
  void initState() {
    super.initState();
    Haptics.play(widget.event);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
