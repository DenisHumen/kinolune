// SPDX-License-Identifier: MPL-2.0
//
// The large title of a page that shrinks into the bar (DSN-046): once the
// large title has scrolled away, its words stay in a low frosted bar at the
// top of the phone, as in the system apps. Outside a phone shell nothing
// changes.

import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show PaGlassMode, PaGlassSettings, PaMotion;

import '../theme/kinolune_theme.dart';
import 'section_active.dart';

/// What the bar shows now: the title and the page it came from.
class InlineTitleController
    extends ValueNotifier<({Object owner, String title, Widget? action})?> {
  InlineTitleController() : super(null);

  /// Pages report after their frame, when the shell may already be gone.
  bool _gone = false;

  void show(Object owner, String title, [Widget? action]) {
    final now = (owner: owner, title: title, action: action);
    if (!_gone && value != now) value = now;
  }

  void hide(Object owner) {
    if (!_gone && value?.owner == owner) value = null;
  }

  @override
  void dispose() {
    _gone = true;
    super.dispose();
  }
}

/// Gives [InlineTitleAnchor]s of the pages the shell's [controller].
class InlineTitleScope extends InheritedWidget {
  const InlineTitleScope({
    super.key,
    required this.controller,
    required super.child,
  });

  final InlineTitleController controller;

  @override
  bool updateShouldNotify(InlineTitleScope oldWidget) =>
      controller != oldWidget.controller;
}

/// Wraps the large title of a page: [title] goes into the bar while [child]
/// is above the visible part of its scroll view.
class InlineTitleAnchor extends StatefulWidget {
  const InlineTitleAnchor({
    super.key,
    required this.title,
    required this.child,
    this.action,
  });

  final String title;

  /// The button of the header, kept at the end of the bar.
  final Widget? action;
  final Widget child;

  @override
  State<InlineTitleAnchor> createState() => _InlineTitleAnchorState();
}

class _InlineTitleAnchorState extends State<InlineTitleAnchor>
    with AutomaticKeepAliveClientMixin {
  InlineTitleController? _controller;
  ScrollPosition? _scroll;
  bool _active = true;

  /// The section's own page; a pushed one has its back button instead.
  bool _root = true;

  // The anchor outlives its place on screen in a lazy list: it is needed
  // exactly when it is scrolled away.
  @override
  bool get wantKeepAlive => _controller != null;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _controller = context
        .dependOnInheritedWidgetOfExactType<InlineTitleScope>()
        ?.controller;
    _active = SectionActive.of(context);
    _root = ModalRoute.of(context)?.isFirst ?? true;
    final scroll = _controller == null
        ? null
        : Scrollable.maybeOf(context, axis: Axis.vertical)?.position;
    if (scroll != _scroll) {
      _scroll?.removeListener(_update);
      _scroll = scroll?..addListener(_update);
    }
    updateKeepAlive();
    _later();
  }

  @override
  void didUpdateWidget(InlineTitleAnchor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.title != widget.title || oldWidget.action != widget.action) {
      _later();
    }
  }

  void _later() =>
      WidgetsBinding.instance.addPostFrameCallback((_) => _update());

  void _update() {
    final controller = _controller;
    if (!mounted || controller == null || !_root) return;
    final scroll = _scroll;
    final box = context.findRenderObject();
    if (!_active || scroll == null || !scroll.hasPixels) {
      return controller.hide(this);
    }
    if (box is! RenderBox || !box.hasSize) return;
    // Scrolled past its own end, less the gap under the words.
    scroll.pixels > box.size.height - 24
        ? controller.show(this, widget.title, widget.action)
        : controller.hide(this);
  }

  @override
  void dispose() {
    _scroll?.removeListener(_update);
    final controller = _controller;
    if (controller?.value?.owner == this) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => controller!.hide(this),
      );
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

/// The bar itself, over the pages of the phone shell.
class InlineTitleBar extends StatelessWidget {
  const InlineTitleBar({
    super.key,
    required this.controller,
    required this.enabled,
  });

  final InlineTitleController controller;

  /// False while a pushed page covers the section's own one.
  final bool enabled;

  static const height = 44.0;

  @override
  Widget build(BuildContext context) {
    final inset = MediaQuery.paddingOf(context);
    final top = inset.top;
    final still = PaMotion.of(context).reduceMotion;
    return Positioned(
      left: 0,
      right: 0,
      top: 0,
      height: top + height,
      child: ValueListenableBuilder(
        valueListenable: controller,
        builder: (context, value, _) {
          final shown = enabled ? value : null;
          return Stack(
            children: [
              Positioned.fill(
                child: IgnorePointer(
                  child: AnimatedSwitcher(
                    duration: Duration(milliseconds: still ? 0 : 180),
                    child: shown == null
                        ? const SizedBox.expand()
                        : _bar(context, inset, shown.title),
                  ),
                ),
              ),
              if (shown?.action case final action?)
                Positioned(
                  right: 12 + inset.right,
                  bottom: 0,
                  top: top,
                  child: action,
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _bar(BuildContext context, EdgeInsets inset, String title) {
    final solid = PaGlassSettings.modeOf(context) == PaGlassMode.opaque;
    final bar = ColoredBox(
      key: const ValueKey('inline-title'),
      color: KColors.bgBase.withValues(alpha: solid ? 1 : .78),
      child: Padding(
        padding: EdgeInsets.only(
          top: inset.top,
          left: 72 + inset.left,
          right: 72 + inset.right,
        ),
        child: Center(
          child: ExcludeSemantics(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textScaler: MediaQuery.textScalerOf(context)
                  .clamp(maxScaleFactor: 1.3),
              style: Theme.of(context).textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
        ),
      ),
    );
    return SizedBox.expand(
      child: solid
          ? bar
          : ClipRect(
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
                child: bar,
              ),
            ),
    );
  }
}
