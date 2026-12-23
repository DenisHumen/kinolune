// SPDX-License-Identifier: MPL-2.0
//
// The background of every page (DSN-030, UI-073): the even palette colour.
// Colour comes from the content, not from decoration: redesign v2's drifting
// spots of light are gone. The page transition (KPageTransitionsBuilder)
// puts one under every page route, so scaffolds are transparent and nothing
// has to remember to draw it.
//
// A detail page washes its top with the artwork colour by [KBackdropTint]
// (e.g. `PaArtAccent` / `PaAccent.muted` of the poster's dominant colour).
//
// Each page is also one card group (PaCardGroupScope, DSN-026): while a
// card shows its preview, the other cards of the page grey out.

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

import 'kinolune_theme.dart';

/// The palette background, washed with the artwork colour of the page.
class KBackdrop extends StatefulWidget {
  const KBackdrop({super.key, required this.child});

  final Widget child;

  @override
  State<KBackdrop> createState() => _KBackdropState();
}

class _KBackdropState extends State<KBackdrop> {
  final _tint = ValueNotifier<Color?>(null);
  final _group = PaCardGroup();

  @override
  void dispose() {
    _tint.dispose();
    _group.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: KColors.bgBase,
      child: _TintScope(
        tint: _tint,
        child: ValueListenableBuilder<Color?>(
          valueListenable: _tint,
          child: PaCardGroupScope(group: _group, child: widget.child),
          builder: (context, tint, child) =>
              _QuietBackdrop(tint: tint, child: child!),
        ),
      ),
    );
  }
}

/// UI-073: the background is even on every platform. A list page is the plain palette
/// colour; a detail page takes the colour of its artwork as one wash from
/// the top that ends by the middle of the screen. No round spots of light
/// and nothing that drifts behind the text.
class _QuietBackdrop extends StatelessWidget {
  const _QuietBackdrop({required this.tint, required this.child});

  final Color? tint;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final on =
        tint != null && PaAmbientLight.modeOf(context) != PaAmbientMode.off;
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fill(
          child: AnimatedOpacity(
            key: const ValueKey('backdrop-wash'),
            opacity: on ? 1 : 0,
            duration: PaMotion.of(context).normal,
            // DSN-053: the light of the film falls through the whole room
            // and changes together with the picture, evenly and slowly.
            child: TweenAnimationBuilder<Color?>(
              tween: ColorTween(end: tint ?? KColors.bgBase),
              duration: PaMotion.of(context)
                  .duration(const Duration(milliseconds: 900)),
              curve: Curves.easeInOut,
              builder: (context, colour, _) {
                final c = colour ?? KColors.bgBase;
                return DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        c.withValues(alpha: .28),
                        c.withValues(alpha: .26),
                        c.withValues(alpha: .16),
                        c.withValues(alpha: .05),
                      ],
                      stops: const [0, .45, .75, 1],
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        child,
      ],
    );
  }
}

class _TintScope extends InheritedWidget {
  const _TintScope({required this.tint, required super.child});

  final ValueNotifier<Color?> tint;

  @override
  bool updateShouldNotify(_TintScope old) => tint != old.tint;
}

/// Tints the ambient light of the page around it with [colour] (a muted
/// artwork colour) while it is in the tree; null keeps the palette light.
class KBackdropTint extends StatefulWidget {
  const KBackdropTint({super.key, required this.colour, required this.child});

  final Color? colour;
  final Widget child;

  @override
  State<KBackdropTint> createState() => _KBackdropTintState();
}

class _KBackdropTintState extends State<KBackdropTint> {
  ValueNotifier<Color?>? _target;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final t = context.getInheritedWidgetOfExactType<_TintScope>()?.tint;
    if (!identical(t, _target)) {
      _set(null);
      _target = t;
      _set(widget.colour);
    }
  }

  @override
  void didUpdateWidget(KBackdropTint old) {
    super.didUpdateWidget(old);
    if (old.colour != widget.colour) _set(widget.colour);
  }

  /// Changes the light after the frame: the backdrop is an ancestor.
  void _set(Color? c) {
    final target = _target;
    if (target == null || target.value == c) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (target.value != c) target.value = c;
    });
  }

  @override
  void dispose() {
    final target = _target;
    if (target != null && target.value == widget.colour) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        // The backdrop may already be gone with its page.
        try {
          target.value = null;
        } on FlutterError {
          // Disposed.
        }
      });
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
