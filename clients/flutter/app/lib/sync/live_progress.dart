// SPDX-License-Identifier: MPL-2.0
//
// The place of a title that another device of the family plays right now
// (SYNC-023): the bar of its card, the movie page and «осталось N мин»
// move with that device, every second, not only once it stops.

import 'package:flutter/widgets.dart';

import '../integration/library.dart';
import '../services/app_services.dart';
import 'handoff.dart';

/// Builds with where [itemId] is on the device that plays it now, or null
/// when no other device does. Rebuilds only when that changes.
class LiveProgress extends StatefulWidget {
  const LiveProgress({super.key, required this.itemId, required this.builder});

  final String itemId;
  final Widget Function(BuildContext context, Progress? live) builder;

  @override
  State<LiveProgress> createState() => _LiveProgressState();
}

class _LiveProgressState extends State<LiveProgress> {
  HandoffController? _handoff;
  Progress? _live;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Marks are also drawn on their own, without the app around (tests).
    final handoff = context
        .getInheritedWidgetOfExactType<Services>()
        ?.notifier
        ?.handoff;
    if (identical(handoff, _handoff)) return;
    _handoff?.removeListener(_onChange);
    _handoff = handoff?..addListener(_onChange);
    _live = handoff?.liveProgress(widget.itemId);
  }

  @override
  void didUpdateWidget(LiveProgress old) {
    super.didUpdateWidget(old);
    _live = _handoff?.liveProgress(widget.itemId);
  }

  @override
  void dispose() {
    _handoff?.removeListener(_onChange);
    super.dispose();
  }

  void _onChange() {
    final live = _handoff?.liveProgress(widget.itemId);
    if (live != _live) setState(() => _live = live);
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _live);
}
