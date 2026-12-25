// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../platform/form_factor.dart';
import '../shell/app_shell.dart' show AppShellState;

/// Where the notice card stands while a [NoticeRoomPage] is open.
abstract final class NoticeRoom {
  /// How far above the bottom of the window; null: at the top, as everywhere
  /// else.
  static final ValueNotifier<double?> bottom = ValueNotifier(null);

  /// The height of the card there, 0 without one.
  static final ValueNotifier<double> card = ValueNotifier(0);

  /// Around the card.
  static const gap = 16.0;

  /// The pages open now; the last one is on top.
  static final List<NoticeRoomPage> _open = [];

  static void _sync() {
    // Pages come and go during a build.
    SchedulerBinding.instance
      ..addPostFrameCallback((_) {
        final page = _open.lastOrNull;
        final mini = page?._mini?.value ?? 0;
        bottom.value = page == null
            ? null
            : page._bottom + gap + (mini > 0 ? mini + gap : 0);
      })
      ..ensureVisualUpdate();
  }
}

/// A page whose first rows and buttons lie where the card usually comes up
/// («Файлы», BUG-355). While it is open the card stands at the bottom, above
/// the tab bar and the mini player; the page adds [noticeRoom] below its
/// list, so that every row can be scrolled clear of the card. Not on a TV:
/// the remote reaches the rows under it.
mixin NoticeRoomPage<T extends StatefulWidget> on State<T> {
  double _bottom = 0;
  ValueNotifier<double?>? _mini;

  /// What the card takes at the bottom of this page now, with the mini
  /// player under it.
  double get noticeRoom {
    final card = NoticeRoom.card.value;
    final bottom = NoticeRoom.bottom.value;
    return card > 0 && bottom != null && NoticeRoom._open.contains(this)
        ? card + bottom - _bottom
        : 0;
  }

  void _onCard() => setState(() {});

  @override
  void initState() {
    super.initState();
    NoticeRoom.card.addListener(_onCard);
    NoticeRoom.bottom.addListener(_onCard);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final mini = context.findAncestorStateOfType<AppShellState>()?.miniHeight;
    if (mini != _mini) {
      _mini?.removeListener(NoticeRoom._sync);
      _mini = mini?..addListener(NoticeRoom._sync);
    }
    _bottom = MediaQuery.paddingOf(context).bottom;
    // Not under another page, nor in a hidden section of the shell.
    final shown =
        FormFactorScope.of(context) != FormFactor.tv &&
        (ModalRoute.isCurrentOf(context) ?? true) &&
        TickerMode.valuesOf(context).enabled;
    NoticeRoom._open.remove(this);
    if (shown) NoticeRoom._open.add(this);
    NoticeRoom._sync();
  }

  @override
  void dispose() {
    NoticeRoom.card.removeListener(_onCard);
    NoticeRoom.bottom.removeListener(_onCard);
    _mini?.removeListener(NoticeRoom._sync);
    NoticeRoom._open.remove(this);
    NoticeRoom._sync();
    super.dispose();
  }
}

/// Tells [NoticeRoom.card] how high the card is.
class NoticeCardHeight extends StatefulWidget {
  const NoticeCardHeight({super.key, required this.child});

  final Widget child;

  @override
  State<NoticeCardHeight> createState() => _NoticeCardHeightState();
}

class _NoticeCardHeightState extends State<NoticeCardHeight> {
  /// The card shown last: the one before it may still fade out.
  static Object? _owner;

  void _measure() {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _owner != this) return;
      final box = context.findRenderObject();
      if (box is RenderBox && box.hasSize) {
        NoticeRoom.card.value = box.size.height;
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _owner = this;
  }

  @override
  void dispose() {
    if (_owner == this) {
      _owner = null;
      SchedulerBinding.instance
        ..addPostFrameCallback((_) {
          if (_owner == null) NoticeRoom.card.value = 0;
        })
        ..ensureVisualUpdate();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _measure();
    return NotificationListener<SizeChangedLayoutNotification>(
      onNotification: (_) {
        _measure();
        return false;
      },
      child: SizeChangedLayoutNotifier(child: widget.child),
    );
  }
}
