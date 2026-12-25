// SPDX-License-Identifier: MPL-2.0
//
// Quick look at a title (BUG-203): Space on the poster under the pointer or
// the focus opens a window in the middle of the screen with its picture,
// facts and overview; Space or Esc closes it. Computers, and an iPad with a
// keyboard (UI-081).

import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../integration/library.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/artwork.dart';
import '../widgets/card_preview.dart';
import '../widgets/k_overlays.dart';
import '../widgets/local_pictures.dart';

/// Opens the quick look at [item]; the buttons close it first.
Future<void> showQuickLook(
  BuildContext context,
  LibraryItem item, {
  VoidCallback? onPlay,
  VoidCallback? onDetails,
}) => showKDialog<void>(
  context: context,
  builder: (context) {
    void close() => Navigator.of(context).pop();
    VoidCallback? after(VoidCallback? run) => run == null
        ? null
        : () {
            close();
            run();
          };
    return Dialog(
      key: const ValueKey('quick-look'),
      clipBehavior: Clip.antiAlias,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(
            LogicalKeyboardKey.space,
            includeRepeats: false,
          ): close,
          const SingleActivator(LogicalKeyboardKey.escape): close,
        },
        child: Focus(
          autofocus: true,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  AspectRatio(
                    aspectRatio: 16 / 9,
                    child: Artwork(
                      url: item.backdropUrl ?? posterOf(context, item),
                      seed: item.id,
                      style: ArtStyle.backdrop,
                    ),
                  ),
                  KItemPreview(
                    item: item,
                    backdropShown: true,
                    overviewLines: 8,
                    onPlay: after(onPlay),
                    onDetails: after(onDetails),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  },
);

/// Opens the quick look when Space is pressed while [active]: the pointer
/// is over [child] or the focus is in it. Space in a text field or on
/// another focused control keeps its own meaning.
class QuickLookKey extends StatefulWidget {
  const QuickLookKey({
    super.key,
    required this.active,
    required this.onOpen,
    required this.child,
  });

  final bool active;

  /// Null: no quick look here.
  final VoidCallback? onOpen;
  final Widget child;

  @override
  State<QuickLookKey> createState() => _QuickLookKeyState();
}

class _QuickLookKeyState extends State<QuickLookKey> {
  final _node = FocusNode(
    debugLabel: 'quick-look',
    canRequestFocus: false,
    skipTraversal: true,
  );
  bool _listening = false;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(QuickLookKey old) {
    super.didUpdateWidget(old);
    _sync();
  }

  @override
  void dispose() {
    if (_listening) FocusManager.instance.removeEarlyKeyEventHandler(_onKey);
    _node.dispose();
    super.dispose();
  }

  void _sync() {
    final want = widget.active && widget.onOpen != null;
    if (want == _listening) return;
    _listening = want;
    // Before the focus tree: Space would open the page of the poster.
    want
        ? FocusManager.instance.addEarlyKeyEventHandler(_onKey)
        : FocusManager.instance.removeEarlyKeyEventHandler(_onKey);
  }

  KeyEventResult _onKey(KeyEvent e) {
    if (e.logicalKey != LogicalKeyboardKey.space ||
        !mounted ||
        !(KDensity.of(context).isDesktop ||
            defaultTargetPlatform == TargetPlatform.iOS) ||
        !(ModalRoute.of(context)?.isCurrent ?? true) ||
        !TickerMode.valuesOf(context).enabled) {
      return KeyEventResult.ignored;
    }
    final primary = FocusManager.instance.primaryFocus;
    final free = primary == null || primary is FocusScopeNode;
    if (!_node.hasFocus && !free) return KeyEventResult.ignored;
    if (e is KeyDownEvent) {
      scheduleMicrotask(() {
        if (mounted) widget.onOpen?.call();
      });
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) =>
      Focus(focusNode: _node, child: widget.child);
}
